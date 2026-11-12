#!/usr/bin/env python3
"""Audit corrected twelve-layer power, clock probes, energy and comparison."""
from pathlib import Path
import json
import re

ROOT = Path('/home/user005/work/encoder_icg_power_opt_20261112_v1')
AUDIT = ROOT / 'power_reconciliation_20261112'
OUT = AUDIT / 'corrected_12layer_icg_macro'


def power(case):
    text = (OUT / case / 'reports/power_groups.rpt').read_text()
    match = re.search(
        r'^Total\s+(\S+) mW\s+(\S+) mW\s+(\S+) uW\s+(\S+) mW',
        text, re.M,
    )
    assert match, case
    groups = {}
    for item in re.finditer(
        r'^\s*(memory|register|combinational|clock_network|black_box)\s+'
        r'(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+\(', text, re.M,
    ):
        groups[item[1]] = {
            'internal_mw': float(item[2]),
            'switching_mw': float(item[3]),
            'leakage_uw': float(item[4]),
            'total_mw': float(item[5]),
        }
    return {
        'internal_mw': float(match[1]),
        'switching_mw': float(match[2]),
        'leakage_uw': float(match[3]),
        'total_mw': float(match[4]),
        'groups': groups,
    }


def annotation(case):
    text = (OUT / case / 'reports/saif_annotation.rpt').read_text()
    result = {}
    for kind in ('Nets', 'Ports', 'Pins'):
        match = re.search(
            rf'^\s*{kind}\s+(\d+)\((\d+\.\d+)%\)\s+(\d+)\((\d+\.\d+)%\)'
            rf'\s+(\d+)\((\d+\.\d+)%\)\s+(\d+)', text, re.M,
        )
        assert match, (case, kind)
        result[kind] = {
            'user_annotated': int(match[1]),
            'user_annotated_percent': float(match[2]),
            'default_activity': int(match[3]),
            'default_activity_percent': float(match[4]),
            'propagated_activity': int(match[5]),
            'propagated_activity_percent': float(match[6]),
            'total': int(match[7]),
        }
    return result


def clock_probe(case):
    text = (OUT / case / 'reports/clock_probe.txt').read_text()
    text = text.split('MANUAL_PRODUCT_GATE_COUNT', 1)[0]
    entries = re.findall(
        r'PIN (\S+)/(CLK|ENCLK)\nNET \S+\n'
        r'switching_activity 0 (\S+)\nstatic_probability 0 (\S+)',
        text,
    )
    grouped = {}
    for pin, port, toggle, probability in entries:
        grouped.setdefault(pin, {})[port] = (float(toggle), float(probability))
    assert len(grouped) == 4, (case, len(grouped))
    for gate, values in grouped.items():
        assert set(values) == {'CLK', 'ENCLK'}, (case, gate, values)
        assert values['CLK'] == values['ENCLK'], (case, gate, values)
    return {
        'status': 'PASS',
        'checked_automatic_gates': len(grouped),
        'gates': grouped,
    }


def duration(case):
    manifest = json.loads((OUT / f'{case}_12layer.json').read_text())
    assert manifest['status'] == 'MAPPED_ICG_SAIF_MERGE_PASS'
    return int(float(manifest['duration_ps']))


def main():
    full = power('full')
    compute = power('compute')
    full_ps = duration('full')
    compute_ps = duration('compute')
    full_energy = full['total_mw'] * full_ps / 1e9
    compute_energy = compute['total_mw'] * compute_ps / 1e9
    assert full_energy > compute_energy, (full_energy, compute_energy)
    capture = json.loads((AUDIT / 'gatelevel/final/capture_12layer_summary.json').read_text())
    assert len(capture) == 12
    assert all(row['status'] == 'E203_RTL_ENCODER_2X2_PASS' for row in capture)
    cycles = sum(row['boot_to_complete_cycles'] for row in capture)
    compute_cycles = sum(row['doorbell_to_done_cycles'] for row in capture)
    assert cycles == 2134812 and compute_cycles == 696060
    for layer in range(12):
        log = (AUDIT / f'gatelevel/vcs_segmented/final/icg_macro_layers/layer{layer:02d}/run.log').read_text()
        assert re.search(r'MAPPED_REPLAY_PASS.*errors=0', log), layer
    reference = json.loads((OUT / 'reference_22.9476mw.json').read_text())
    reference_power = float(reference['power']['top_idle_gate']['total_mw'])
    reference_energy = float(reference['energy']['top_idle_gate_twelve_layer_uj'])
    reference_throughput = float(reference['performance']['task_per_second'])
    reference_area = float(reference['performance']['area_mm2'])
    throughput = 150e6 / cycles
    area = 0.955539692064
    result = {
        'status': 'KWT1_12LAYER_MAPPED_ICG_MACRO_POWER_AUDIT_PASS',
        'candidate_commit': '22251a9ce4866a43fea0801f974b1f012665484d',
        'method': 'RTL SAIF plus mapped-netlist SAIF for 1306 automatic ICGs and all 140 SRAM macros through their parent banks',
        'functional': {
            'twelve_rtl_capture_runs_pass': True,
            'twelve_mapped_replay_runs_pass': True,
            'mapped_automatic_icg_count': 1306,
            'mapped_sram_macro_count': 140,
            'cycles_12layer': cycles,
            'compute_cycles_12layer': compute_cycles,
            'ms_12layer_at_150mhz': cycles / 150e3,
            'throughput_12layer_s': throughput,
        },
        'full_window': {
            'duration_ps': full_ps,
            'power': full,
            'energy_12layer_uj': full_energy,
            'energy_single_layer_average_uj': full_energy / 12,
            'saif_annotation': annotation('full'),
            'clock_probe': clock_probe('full'),
        },
        'compute_window': {
            'duration_ps': compute_ps,
            'power': compute,
            'energy_12layer_uj': compute_energy,
            'saif_annotation': annotation('compute'),
            'clock_probe': clock_probe('compute'),
        },
        'energy_additivity': {
            'status': 'PASS_FULL_TASK_ENERGY_EXCEEDS_COMPUTE_SUBWINDOW',
            'full_minus_compute_uj': full_energy - compute_energy,
        },
        'comparison_with_22.9476mw_branch': {
            'reference_branch': 'final/encoder-2mxe-2lane-icg-22.9476mw',
            'reference_commit': '5f7d0805bf3bce62f2eb074df836509f5458b153',
            'reference_full_power_mw': reference_power,
            'candidate_full_power_mw': full['total_mw'],
            'full_power_change_mw': full['total_mw'] - reference_power,
            'full_power_change_percent': (full['total_mw'] / reference_power - 1) * 100,
            'reference_energy_12layer_uj': reference_energy,
            'candidate_energy_12layer_uj': full_energy,
            'energy_change_percent': (full_energy / reference_energy - 1) * 100,
            'reference_throughput_12layer_s': reference_throughput,
            'candidate_throughput_12layer_s': throughput,
            'throughput_change_percent': (throughput / reference_throughput - 1) * 100,
            'reference_area_mm2': reference_area,
            'candidate_area_mm2': area,
            'area_change_percent': (area / reference_area - 1) * 100,
        },
        'scope': 'AI Engine including clock_network and 132 SP + 8 TP macros; E203, TCM and external 512 KiB shared SRAM power excluded',
        'limitations': [
            'Pre-CTS DC estimate, not post-layout power signoff',
            'Automatic ICG and SRAM pin activities are measured on the mapped netlist; remaining nets and pins still include DC propagation/default activity',
            'The 22.9476 mW reference uses its original RTL SAIF plus DC propagation, so methodology differs in direct-annotation coverage',
            'Throughput is calculated from exact 150 MHz cycle counts; energy uses the integer-picosecond SAIF durations',
        ],
    }
    (OUT / 'verification_summary.json').write_text(json.dumps(result, indent=2))
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
