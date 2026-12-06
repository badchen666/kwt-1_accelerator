b="$1"
base='/home/user005/work/mx33_integration_20261125.i5uxrsay/4-ln2-x-dir-ffn/ABCD'
repo='/home/user005/work/2026_design_hosted_20261106/project'
export K64_PLATFORM_LIBERTY='/home/user005/asic_lib/platform_hbirdv2_original/rtl/e203/mem_gen'
readarray -t libs < <(python3 - "$base" "$repo" "$K64_PLATFORM_LIBERTY" <<'PY'
import hashlib,json,sys
from pathlib import Path
base,repo,original=map(Path,sys.argv[1:])
check=json.loads((repo/'release/licenses/hbirdv2_provenance.json').read_text())['files']
for macro in ('RAMSP8KX32','ROM1KX32'):
 path=original/macro/'lib'/f'{macro}_ss_0p99v_0p99v_125c.lib'
 if hashlib.sha256(path.read_bytes()).hexdigest()!=check[str(Path('rtl/e203/mem_gen')/path.relative_to(original))]:
  raise ValueError(f'Original Liberty changed: {macro}')
binding=json.loads((base/'soc_map_ss/binding.json').read_text())['library_sha256']
for path,sha in sorted(binding.items(),key=lambda v:'scc40nll' not in v[0]):
 if hashlib.sha256(Path(path).read_bytes()).hexdigest()!=sha: raise ValueError('SS binding changed')
 print(path)
PY
)
test "${#libs[@]}" = 5
export K64_STD_DB="${libs[0]}" K64_MEMORY_DBS="${libs[*]:1}"
export K64_PLATFORM_DDC="$base/soc_map_ss/netlist/e203_soc_top.ddc" K64_PLATFORM_RTL="$base/rtl_mx33/source/hardware/rtl"
export K64_AI_DDC="$b/map_ai/netlist/k64_nice_bridge.ddc" K64_NATIVE_TOP="$b/driver/e203_soc_top_ports.v"
export K64_ENGINE="$b/engine" K64_BRIDGE="$b/driver/k64_nice_bridge.sv"
export K64_SOC_DDC="$b/map_soc/netlist/e203_soc_top.ddc"
