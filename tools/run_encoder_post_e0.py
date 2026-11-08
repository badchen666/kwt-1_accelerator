#!/usr/bin/env python3
"""E0 cycle-level scheduler for the KWT-1 post-Wc dataflow plan.

The measured Attention/PV prefix is intentionally outside this model.  The model
starts at Wc and checks row-group dependencies, one shared MXE, one background
DMA request stream, 32 B/cycle read plus 32 B/cycle write arbitration, and
single-port Activation Bank ownership.  It is a scheduling model, not a numeric
LayerNorm/GELU model and not RTL.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "vxe_design" / "results" / "encoder_post_e0"
GROUPS = 25
ENTRY_BYTES = 132
LN_GROUP_ENTRIES = 2
LN_GROUP_BYTES = LN_GROUP_ENTRIES * ENTRY_BYTES
G_LO_BYTES = 128 * ENTRY_BYTES
G_HI_BYTES = 72 * ENTRY_BYTES
XPRIME_LO_BYTES = 32 * ENTRY_BYTES
XPRIME_HI_BYTES = 18 * ENTRY_BYTES
WEIGHT_BYTES = 128 * ENTRY_BYTES
READ_BW = 32.0
WRITE_BW = 32.0
# Measured current Attention stages plus the theoretical A_hi quantization tail.
MEASURED_QKV_QK = 5062
MEASURED_PV = 1696
A_HI_QUANT_TAIL = 280
PREFIX = MEASURED_QKV_QK + MEASURED_PV + A_HI_QUANT_TAIL


class ModelError(RuntimeError):
    pass


class E0Model:
    def __init__(self, ln_cycles=183, ffn1_compute_cycles=128, next_qkv=False,
                 layer0_fp32_residual=False, max_cycles=50000):
        self.ln_cycles = ln_cycles
        self.ffn1_compute_cycles = ffn1_compute_cycles
        self.next_qkv = next_qkv
        self.layer0_fp32_residual = layer0_fp32_residual
        self.max_cycles = max_cycles
        self.t = 0
        self.errors = []
        self.bank = [None, None]
        self.bank_conflicts = 0
        self.read_bytes = 0.0
        self.write_bytes = 0.0
        self.max_read = 0.0
        self.max_write = 0.0
        self.dma_stall_cycles = 0
        self.entry_stall_cycles = 0
        self.ffn1_wait_cycles = 0
        self.ffn2_wait_cycles = 0
        self.nextq_wait_hi = 0
        self.events = {}

        self.wc_cycle = 0
        self.r1_ready = 0
        self.r2_ready = 0

        self.ln = [self._new_ln_state(), self._new_ln_state()]

        self.x1_state = [0] * GROUPS  # 0 new, 1 loading, 2 ready, 3 computing, 4 done
        self.x1_dma_remaining = {}
        self.ffn1_compute_g = None
        self.ffn1_remaining = 0
        self.ffn1_completed = 0
        self.w2_remaining = WEIGHT_BYTES
        self.w2_started = False

        self.g_lo_state = 0  # 0 new, 1 loading, 2 ready
        self.g_lo_remaining = G_LO_BYTES
        self.g_hi_state = 0
        self.g_hi_remaining = G_HI_BYTES
        self.ffn2_started = False
        self.ffn2_compute_g = None
        self.ffn2_remaining = 0
        self.ffn2_completed = 0

        self.xprime_lo_state = 0
        self.xprime_lo_remaining = XPRIME_LO_BYTES
        self.xprime_hi_state = 0
        self.xprime_hi_remaining = XPRIME_HI_BYTES
        self.nextq_stage = -1
        self.nextq_remaining = 0
        self.nextq_stages = [("Q_lo", 512), ("K_lo", 512), ("V_lo", 512),
                             ("Q_hi", 288), ("K_hi", 288), ("V_hi", 288)]
        self.nextq_done = False

    def _new_ln_state(self):
        return {"next": 0, "active": None, "entry_group": None,
                "entry_remaining": 0, "ready": [False] * GROUPS,
                "entry_done": 0, "last_core": None, "last_entry": None}

    def reserve(self, index, owner):
        if self.bank[index] is not None:
            self.bank_conflicts += 1
            raise ModelError(f"bank AB{index} conflict: {self.bank[index]} -> {owner} at {self.t}")
        self.bank[index] = owner

    def release(self, index, owner):
        if self.bank[index] != owner:
            self.bank_conflicts += 1
            raise ModelError(f"bank AB{index} release mismatch: {self.bank[index]} != {owner} at {self.t}")
        self.bank[index] = None

    def _start_ln_if_ready(self, which, ready_count):
        # Layer 0 keeps its external residual in FP32.  During Wc that stream
        # consumes the whole 32 B/cycle read port, so LN1 input must wait until
        # Wc completes instead of silently exceeding the physical bandwidth.
        if which == 0 and self.layer0_fp32_residual and self.wc_cycle < 800:
            return
        ln = self.ln[which]
        if ln["active"] is None and ln["next"] < ready_count:
            ln["active"] = {"group": ln["next"], "age": 0}
            ln["next"] += 1

    def _ln_is_input(self, ln):
        return ln["active"] is not None and ln["active"]["age"] < 32

    def _ln_is_residual_write(self, ln):
        return ln["active"] is not None and ln["active"]["age"] >= self.ln_cycles - 32

    def _finish_ln_cycle(self, which):
        ln = self.ln[which]
        active = ln["active"]
        if active is None:
            return
        active["age"] += 1
        if active["age"] == self.ln_cycles:
            if ln["entry_remaining"] > 0:
                raise ModelError(f"LN{which + 1} Entry queue overflow at {self.t}")
            group = active["group"]
            ln["entry_group"] = group
            ln["entry_remaining"] = LN_GROUP_BYTES
            ln["last_core"] = self.t + 1
            ln["active"] = None

    def _finish_entry_cycle(self, which, grant):
        ln = self.ln[which]
        if ln["entry_remaining"] <= 0:
            return
        used = min(grant, ln["entry_remaining"])
        ln["entry_remaining"] -= used
        self.write_bytes += used
        if grant < 1e-9:
            self.entry_stall_cycles += 1
        if ln["entry_remaining"] <= 1e-9:
            group = ln["entry_group"]
            ln["ready"][group] = True
            ln["entry_done"] += 1
            ln["last_entry"] = self.t + 1
            ln["entry_group"] = None
            ln["entry_remaining"] = 0

    def _create_x1_dma(self, jobs):
        if self.ffn1_completed >= GROUPS:
            return
        if not hasattr(self, "x1_dma_remaining"):
            self.x1_dma_remaining = {}
        # A descriptor remains a DMA candidate until all 264 bytes have been
        # transferred.  Recreate its job from persistent state every cycle so
        # arbitration cannot turn a one-cycle grant into a false completion.
        for g in range(GROUPS):
            if self.x1_state[g] == 1:
                jobs.append({"kind": "X1", "group": g, "bank": g % 2,
                             "remaining": self.x1_dma_remaining.get(g, LN_GROUP_BYTES),
                             "priority": 0})
                return
        for g in range(GROUPS):
            index = g % 2
            if (self.x1_state[g] == 0 and self.ln[0]["ready"][g]
                    and self.bank[index] is None):
                # The bank is reusable only after group g-2 has completely
                # finished; an occupied bank applies backpressure to creation.
                self.reserve(index, f"X1_g{g}")
                self.x1_state[g] = 1
                self.x1_dma_remaining[g] = LN_GROUP_BYTES
                jobs.append({"kind": "X1", "group": g, "bank": index,
                             "remaining": LN_GROUP_BYTES, "priority": 0})
                return

    def _create_background_jobs(self, jobs):
        if self.wc_cycle >= 800 and not self.w2_started:
            self.w2_started = True
        if self.w2_started and self.w2_remaining > 0:
            jobs.append({"kind": "W2", "group": None, "bank": None,
                         "remaining": self.w2_remaining, "priority": 4})

        # Group 23 uses AB1; after it completes, AB1 can hold G_lo while
        # group 24 uses AB0.  This avoids a false third-buffer requirement.
        if self.ffn1_completed >= 24 and self.g_lo_state == 0:
            self.reserve(1, "G_lo")
            self.g_lo_state = 1
        if self.g_lo_state == 1:
            jobs.append({"kind": "G_lo", "group": None, "bank": 1,
                         "remaining": getattr(self, "g_lo_remaining", G_LO_BYTES), "priority": 2})

        if self.ffn2_started and self.g_hi_state == 0:
            self.reserve(0, "G_hi")
            self.g_hi_state = 1
        if self.g_hi_state == 1:
            jobs.append({"kind": "G_hi", "group": None, "bank": 0,
                         "remaining": getattr(self, "g_hi_remaining", G_HI_BYTES), "priority": 1})

        # Xprime descriptors are group-granular.  Once the destination bank is
        # free, DMA may consume every completed LN2 group instead of waiting for
        # the whole lo/hi half; produced bytes provide explicit flow control.
        if (self.next_qkv and self.ffn2_completed >= 16 and self.ln[1]["entry_done"] >= 1
                and self.xprime_lo_state == 0):
            self.reserve(1, "Xprime_lo")
            self.xprime_lo_state = 1
        if self.xprime_lo_state == 1:
            produced = min(self.ln[1]["entry_done"], 16) * LN_GROUP_BYTES
            transferred = XPRIME_LO_BYTES - self.xprime_lo_remaining
            available = max(0.0, produced - transferred)
            remaining = min(self.xprime_lo_remaining, available)
            if remaining > 1e-9:
                jobs.append({"kind": "Xprime_lo", "group": None, "bank": 1,
                             "remaining": remaining, "priority": 1})

        if (self.next_qkv and self.ffn2_completed >= 25 and self.ln[1]["entry_done"] >= 17
                and self.xprime_hi_state == 0):
            self.reserve(0, "Xprime_hi")
            self.xprime_hi_state = 1
        if self.xprime_hi_state == 1:
            produced = max(0, min(self.ln[1]["entry_done"], GROUPS) - 16) * LN_GROUP_BYTES
            transferred = XPRIME_HI_BYTES - self.xprime_hi_remaining
            available = max(0.0, produced - transferred)
            remaining = min(self.xprime_hi_remaining, available)
            if remaining > 1e-9:
                jobs.append({"kind": "Xprime_hi", "group": None, "bank": 0,
                             "remaining": remaining, "priority": 1})

    def _complete_dma(self, job, used):
        kind = job["kind"]
        remaining = getattr(self, {"X1": "x1_dma_remaining", "W2": "w2_remaining",
                                   "G_lo": "g_lo_remaining", "G_hi": "g_hi_remaining",
                                   "Xprime_lo": "xprime_lo_remaining",
                                   "Xprime_hi": "xprime_hi_remaining"}[kind],
                            LN_GROUP_BYTES if kind == "X1" else None)
        # X1 jobs are created every cycle from state; their remaining bytes are
        # stored on the group-specific side table.
        if kind == "X1":
            if not hasattr(self, "x1_dma_remaining"):
                self.x1_dma_remaining = {}
            remaining = self.x1_dma_remaining.get(job["group"], LN_GROUP_BYTES)
        remaining -= used
        if kind == "X1":
            self.x1_dma_remaining[job["group"]] = remaining
        else:
            attr = {"W2": "w2_remaining", "G_lo": "g_lo_remaining", "G_hi": "g_hi_remaining",
                    "Xprime_lo": "xprime_lo_remaining", "Xprime_hi": "xprime_hi_remaining"}[kind]
            setattr(self, attr, remaining)
        if remaining > 1e-9:
            return
        g = job["group"]
        if kind == "X1":
            self.x1_state[g] = 2
        elif kind == "G_lo":
            self.g_lo_state = 2
            self.events["g_lo_ready"] = self.t + 1
        elif kind == "G_hi":
            self.g_hi_state = 2
            self.events["g_hi_ready"] = self.t + 1
        elif kind == "Xprime_lo":
            self.xprime_lo_state = 2
            self.events["xprime_lo_ready"] = self.t + 1
        elif kind == "Xprime_hi":
            self.xprime_hi_state = 2
            self.events["xprime_hi_ready"] = self.t + 1
        elif kind == "W2":
            self.events["w2_ready"] = self.t + 1

    def _mx_cycle(self):
        wc_active = self.wc_cycle < 800
        ffn1_active = self.ffn1_compute_g is not None
        ffn2_active = self.ffn2_compute_g is not None

        if wc_active:
            self.wc_cycle += 1
            if self.wc_cycle % 32 == 0:
                self.r1_ready += 1
            if self.wc_cycle == 800:
                self.events["wc_done"] = self.t + 1
            return wc_active, ffn1_active, ffn2_active

        if self.ffn1_completed < GROUPS:
            if self.ffn1_compute_g is None:
                candidates = [g for g in range(GROUPS) if self.x1_state[g] == 2]
                if candidates:
                    g = candidates[0]
                    self.x1_state[g] = 3
                    self.ffn1_compute_g = g
                    self.ffn1_remaining = self.ffn1_compute_cycles
                    ffn1_active = True
                    if g == 0:
                        self.events["ffn1_start"] = self.t
                else:
                    self.ffn1_wait_cycles += 1
            if self.ffn1_compute_g is not None:
                g = self.ffn1_compute_g
                self.ffn1_remaining -= 1
                if self.ffn1_remaining == 0:
                    self.x1_state[g] = 4
                    self.release(g % 2, f"X1_g{g}")
                    self.ffn1_compute_g = None
                    self.ffn1_completed += 1
                    self.events[f"ffn1_g{g}_done"] = self.t + 1
            return wc_active, ffn1_active, ffn2_active

        if not self.ffn2_started:
            if self.g_lo_state == 2 and self.w2_remaining <= 1e-9:
                self.ffn2_started = True
                self.events["ffn2_start"] = self.t
            else:
                self.ffn2_wait_cycles += 1
                return wc_active, ffn1_active, ffn2_active

        if self.ffn2_completed < GROUPS:
            if self.ffn2_compute_g is None:
                if self.ffn2_completed >= 16 and self.g_hi_state != 2:
                    self.ffn2_wait_cycles += 1
                    return wc_active, ffn1_active, ffn2_active
                g = self.ffn2_completed
                self.ffn2_compute_g = g
                self.ffn2_remaining = 128
                ffn2_active = True
            if self.ffn2_compute_g is not None:
                self.ffn2_remaining -= 1
                if self.ffn2_remaining == 0:
                    self.ffn2_compute_g = None
                    self.ffn2_completed += 1
                    self.r2_ready += 1
                    if self.ffn2_completed == 16:
                        self.release(1, "G_lo")
                        self.events["ffn2_lo_done"] = self.t + 1
                    if self.ffn2_completed == GROUPS:
                        self.release(0, "G_hi")
                        self.events["ffn2_done"] = self.t + 1
        return wc_active, ffn1_active, ffn2_active

    def _nextq_cycle(self):
        if not self.next_qkv or self.nextq_done or self.ffn2_completed < GROUPS:
            return
        if self.nextq_stage == -1:
            if self.xprime_lo_state == 2:
                self.nextq_stage = 0
                self.nextq_remaining = self.nextq_stages[0][1]
                self.events["nextq_start"] = self.t
            return
        if self.nextq_stage == 3 and self.nextq_remaining == self.nextq_stages[3][1]:
            if self.xprime_hi_state != 2:
                self.nextq_wait_hi += 1
                return
        self.nextq_remaining -= 1
        if self.nextq_remaining == 0:
            name, _ = self.nextq_stages[self.nextq_stage]
            self.events[f"nextq_{name}_done"] = self.t + 1
            if self.nextq_stage == 5:
                self.nextq_done = True
                self.release(0, "Xprime_hi")
                self.release(1, "Xprime_lo")
                self.events["nextq_done"] = self.t + 1
            else:
                self.nextq_stage += 1
                self.nextq_remaining = self.nextq_stages[self.nextq_stage][1]

    def run(self):
        while self.t < self.max_cycles:
            self._start_ln_if_ready(0, self.r1_ready)
            self._start_ln_if_ready(1, self.r2_ready)
            jobs = []
            self._create_x1_dma(jobs)
            self._create_background_jobs(jobs)

            # The next-layer scheduler sees only matrix completions from prior
            # cycles, preventing QKV from issuing in FFN2's final compute cycle.
            self._nextq_cycle()
            # Advance the current-layer matrix scheduler before bandwidth
            # arbitration so a newly started FFN2 group's first read is counted.
            wc_active, ffn1_active, ffn2_active = self._mx_cycle()

            residual_read = 0.0
            if wc_active:
                residual_read = 32.0 if self.layer0_fp32_residual else 16.0
            elif ffn2_active:
                # FFN2 emits 4x64 outputs in 128 cycles: two FX16 residuals
                # per cycle on average, hence 4 B/cycle rather than 16 B/cycle.
                residual_read = 4.0
            ln_read = 16.0 if any(self._ln_is_input(ln) for ln in self.ln) else 0.0
            high_read = residual_read + ln_read
            if high_read > READ_BW + 1e-9:
                raise ModelError(f"high-priority read overflow {high_read} at {self.t}")

            dma_grant = 0.0
            if jobs:
                job = sorted(jobs, key=lambda item: item["priority"])[0]
                dma_grant = min(READ_BW - high_read, job["remaining"])
                if dma_grant > 1e-9:
                    self._complete_dma(job, dma_grant)
                else:
                    self.dma_stall_cycles += 1
            read_now = high_read + dma_grant
            self.read_bytes += read_now
            self.max_read = max(self.max_read, read_now)

            high_write = 0.0
            if wc_active:
                high_write += 16.0
            if ffn1_active:
                # Eight Entries per group are spread over the group's compute
                # occupancy; fewer GELU lanes reduce, not increase, write rate.
                high_write += 8.25 * (128 / self.ffn1_compute_cycles)
            if ffn2_active:
                high_write += 4.0
            if any(self._ln_is_residual_write(ln) for ln in self.ln):
                high_write += 16.0
            if high_write > WRITE_BW + 1e-9:
                raise ModelError(f"high-priority write overflow {high_write} at {self.t}")
            # Only one Entry stream may use the shared write port in a cycle.
            # LN1 has fixed priority if a future multi-layer schedule overlaps
            # the two streams; the other stream observes explicit backpressure.
            entry_owner = 0 if self.ln[0]["entry_remaining"] > 0 else 1
            entry_grant = min(WRITE_BW - high_write,
                              self.ln[entry_owner]["entry_remaining"])
            self.write_bytes += high_write
            self.max_write = max(self.max_write, high_write + entry_grant)
            for which in (0, 1):
                grant = min(entry_grant, self.ln[which]["entry_remaining"]) if which == entry_owner else 0.0
                self._finish_entry_cycle(which, grant)
            self._finish_ln_cycle(0)
            self._finish_ln_cycle(1)

            self.t += 1
            single_done = (self.ffn2_completed == GROUPS and self.ln[1]["entry_done"] == GROUPS)
            if (self.next_qkv and self.nextq_done) or (not self.next_qkv and single_done):
                break
        else:
            raise ModelError("simulation did not converge: possible deadlock")

        if self.ffn1_completed != GROUPS or self.ffn2_completed != GROUPS:
            raise ModelError("not all matrix groups completed")
        if self.ln[0]["entry_done"] != GROUPS or self.ln[1]["entry_done"] != GROUPS:
            raise ModelError("not all LN groups completed")
        return self.summary()

    def summary(self):
        ffn2_done = self.events["ffn2_done"]
        ln2_tail = max(0, self.ln[1]["last_entry"] - ffn2_done)
        dma_read_bytes = (GROUPS * LN_GROUP_BYTES + WEIGHT_BYTES
                          + G_LO_BYTES + G_HI_BYTES)
        if self.next_qkv:
            dma_read_bytes += XPRIME_LO_BYTES + XPRIME_HI_BYTES
        expected_read = (800 * (32 if self.layer0_fp32_residual else 16)
                         + 2 * GROUPS * 32 * 16  # LN1/LN2 input
                         + GROUPS * 128 * 4      # FFN2 FX16 residual
                         + dma_read_bytes)
        expected_write = (800 * 16                # Wc R1 FX16
                          + GROUPS * 8 * ENTRY_BYTES  # FFN1 G Entries
                          + GROUPS * 128 * 4      # FFN2 R2 FX16
                          + 2 * GROUPS * 32 * 16  # LN1/LN2 residual copies
                          + 2 * GROUPS * LN_GROUP_BYTES)
        return {
            "status": "PASS" if self.bank_conflicts == 0 else "FAIL",
            "scope": "post-Wc cycle model; measured Attention/PV prefix added only for full-layer reporting",
            "byte_accounting": {
                "expected_read_bytes": expected_read,
                "actual_read_bytes": self.read_bytes,
                "expected_write_bytes": expected_write,
                "actual_write_bytes": self.write_bytes,
                "read_match": abs(self.read_bytes - expected_read) < 1e-6,
                "write_match": abs(self.write_bytes - expected_write) < 1e-6,
            },
            "configuration": {
                "ln_cycles_per_group": self.ln_cycles,
                "ffn1_cycles_per_group": self.ffn1_compute_cycles,
                "next_qkv": self.next_qkv,
                "layer0_fp32_residual": self.layer0_fp32_residual,
                "read_write_bytes_per_cycle": [READ_BW, WRITE_BW]
            },
            "post_wc_cycles": self.t,
            "single_encoder_cycles_including_prefix": self.t + PREFIX,
            "single_encoder_microseconds_at_150mhz": (self.t + PREFIX) / 150.0,
            "prefix_cycles": {"qkv_qk_measured": MEASURED_QKV_QK, "pv_measured": MEASURED_PV,
                              "a_hi_quant_tail_estimate": A_HI_QUANT_TAIL, "total": PREFIX},
            "events": self.events,
            "ln1": {"last_core": self.ln[0]["last_core"], "last_entry": self.ln[0]["last_entry"],
                    "groups": self.ln[0]["entry_done"]},
            "ln2": {"last_core": self.ln[1]["last_core"], "last_entry": self.ln[1]["last_entry"],
                    "groups": self.ln[1]["entry_done"], "exposed_tail_after_ffn2": ln2_tail},
            "bandwidth": {"read_bytes": self.read_bytes, "write_bytes": self.write_bytes,
                          "max_read_bytes_per_cycle": self.max_read,
                          "max_write_bytes_per_cycle": self.max_write,
                          "average_read_bytes_per_cycle": self.read_bytes / self.t,
                          "average_write_bytes_per_cycle": self.write_bytes / self.t,
                          "dma_stall_cycles": self.dma_stall_cycles,
                          "entry_write_stall_cycles": self.entry_stall_cycles},
            "schedule": {"bank_conflicts": self.bank_conflicts,
                         "ffn1_wait_cycles": self.ffn1_wait_cycles,
                         "ffn2_wait_cycles": self.ffn2_wait_cycles,
                         "nextq_wait_hi": self.nextq_wait_hi},
            "shared_encoder_service": {"ffn1_gelu_cycles": self.ffn1_compute_cycles,
                                       "ln_normalize_cycles": 32,
                                       "total_per_ln_group": self.ffn1_compute_cycles + 32,
                                       "within_ln_interval": self.ffn1_compute_cycles + 32 <= self.ln_cycles}
        }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", type=Path, default=OUT)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    scenarios = {
        "conservative_ln183": dict(ln_cycles=183, ffn1_compute_cycles=128, next_qkv=False),
        "typical_ln157": dict(ln_cycles=157, ffn1_compute_cycles=128, next_qkv=False),
        "area_gelu4_ln183": dict(ln_cycles=183, ffn1_compute_cycles=256, next_qkv=False),
        "steady_nextq_ln183": dict(ln_cycles=183, ffn1_compute_cycles=128, next_qkv=True),
        "layer0_fp32_ln183": dict(ln_cycles=183, ffn1_compute_cycles=128, next_qkv=False,
                                  layer0_fp32_residual=True),
    }
    results = {}
    for name, cfg in scenarios.items():
        result = E0Model(**cfg).run()
        results[name] = result
        (args.out / f"{name}.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n",
                                                encoding="utf-8")
    conservative = results["conservative_ln183"]
    checks = {
        "all_scenarios_pass": all(r["status"] == "PASS" for r in results.values()),
        "zero_bank_conflicts": all(r["schedule"]["bank_conflicts"] == 0 for r in results.values()),
        "bandwidth_never_exceeded": all(r["bandwidth"]["max_read_bytes_per_cycle"] <= 32
                                        and r["bandwidth"]["max_write_bytes_per_cycle"] <= 32
                                        for r in results.values()),
        "byte_accounting_exact": all(r["byte_accounting"]["read_match"]
                                     and r["byte_accounting"]["write_match"]
                                     for r in results.values()),
        "conservative_single_layer_under_20000": conservative["single_encoder_cycles_including_prefix"] <= 20000,
        "g_hi_ready_before_ffn2_hi": all(r["events"]["g_hi_ready"] <= r["events"].get("ffn2_lo_done", 10**9)
                                         for r in results.values()),
        "ln2_hidden_by_next_qkv": results["steady_nextq_ln183"]["schedule"]["nextq_wait_hi"] == 0,
        "shared_encoder_capacity_conservative": conservative["shared_encoder_service"]["within_ln_interval"],
    }
    warnings = []
    if not results["typical_ln157"]["shared_encoder_service"]["within_ln_interval"]:
        warnings.append("At 157 cycles/LN group, 128+32 shared-encoder service exceeds one group interval by 3 cycles; buffering and RTL arbitration remain mandatory.")
    if not results["area_gelu4_ln183"]["shared_encoder_service"]["within_ln_interval"]:
        warnings.append("The 4-lane GELU comparison cannot hide 256+32 cycles of shared-encoder service inside a 183-cycle LN interval.")
    summary = {"status": "PASS" if all(checks.values()) else "FAIL", "checks": checks,
               "warnings": warnings,
               "scenarios": results,
               "limitations": [
                   "Q/K/V, QK, Softmax and PV use measured stage totals rather than re-simulated RTL events.",
                   "A_hi tail is a 4-cycle/block estimate.",
                   "LN group service is parameterized as 157/183 cycles; no arithmetic is recomputed.",
                   "GELU 4-lane mode doubles FFN1 group occupancy as a first-order comparison.",
                   "Shared E4M3 service is checked as a capacity inequality, not yet as an RTL arbitration waveform.",
                   "No complete-Encoder RTL, full rsqrt DC, or numerical accuracy claim is made."
               ]}
    (args.out / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n",
                                            encoding="utf-8")
    print(json.dumps({"status": summary["status"], "checks": checks,
                      "single_layer": {
                          name: {"cycles": r["single_encoder_cycles_including_prefix"],
                                 "microseconds": r["single_encoder_microseconds_at_150mhz"]}
                          for name, r in results.items() if not r["configuration"]["next_qkv"]},
                      "steady_nextq_wait_hi": results["steady_nextq_ln183"]["schedule"]["nextq_wait_hi"]},
                     ensure_ascii=False, indent=2))
    if summary["status"] != "PASS":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
