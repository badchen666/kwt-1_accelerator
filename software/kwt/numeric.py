"""Future numerical backends must implement the complete declared contract."""
from dataclasses import dataclass, asdict

@dataclass(frozen=True)
class FormatConfig:
    backend: str
    encoding: str
    accumulation: str
    rounding: str
    overflow: str
    group_size: int = 0
    version: int = 1

def _unsupported(*args, **kwargs):
    raise NotImplementedError('No accepted bit-accurate numerical backend yet; select and validate a numerical contract first')

encode_params = _unsupported
encode_input = _unsupported
run_numeric_encoder = _unsupported
decode_output = _unsupported
