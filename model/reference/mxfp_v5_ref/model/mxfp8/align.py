"""Right-shift with jam-style sticky, matching ``rshift_jam_16`` in
``rtl/compat/mxfp8_block_acc.v``.

For a 16-bit input ``value`` and shift amount ``shamt``:

- ``shamt == 0``       : passthrough
- ``shamt >= 16``      : output is ``|value`` in bit 0
- otherwise            : output is ``(value >> shamt) | sticky``,
                         where ``sticky = OR of the bits being shifted out``.

The function is pure data-flow, no clock, and only operates on 16-bit values.
The reason RTL uses jam (rather than RNE) at the per-lane alignment stage is
that the final RNE happens at ``mxfp8_fp32_pack`` after the entire stream
accumulation; jam preserves the "any non-zero below the shift" information
in the LSB without the cost of guard/round/sticky bits.
"""

__all__ = ["rshift_jam_16", "rshift_jam_general"]


def rshift_jam_16(value: int, shamt: int) -> int:
    """Mirror ``rshift_jam_16`` from ``rtl/compat/mxfp8_block_acc.v`` for 16-bit data.

    Input ``value`` is masked to 16 bits before processing, matching the
    RTL where the input port is ``[15:0]``. Negative ``shamt`` raises
    ValueError (the RTL has unsigned 5-bit shamt).
    """
    if shamt < 0:
        raise ValueError(f"shamt must be non-negative, got {shamt}")
    v = value & 0xFFFF
    if shamt == 0:
        return v
    if shamt >= 16:
        return 1 if v else 0
    mask = (1 << shamt) - 1
    sticky = 1 if (v & mask) else 0
    return ((v >> shamt) | sticky) & 0xFFFF


def rshift_jam_general(value: int, shamt: int, width: int) -> int:
    """Generalized jam right-shift for ``width``-bit unsigned operands.

    Used to mirror ``wallace_variable_shifter``'s right-shift path
    (``abs_value`` is up to ``OUT_W+1 = 65`` bits).
    """
    if shamt < 0:
        raise ValueError(f"shamt must be non-negative, got {shamt}")
    if width <= 0:
        raise ValueError(f"width must be positive, got {width}")
    mask_full = (1 << width) - 1
    v = value & mask_full
    if shamt == 0:
        return v
    if shamt >= width:
        return 1 if v else 0
    mask = (1 << shamt) - 1
    sticky = 1 if (v & mask) else 0
    return ((v >> shamt) | sticky) & mask_full
