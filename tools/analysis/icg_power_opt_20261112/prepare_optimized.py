"""Apply same-cycle, valid-qualified gating without changing numerical arithmetic."""
from pathlib import Path
import json,re,shutil
from common import *
from prepare_baseline import prepare_source


def replace(s,old,new):
    assert s.count(old)==1,(old[:100],s.count(old))
    return s.replace(old,new)


def gate(name,clock,wake,rst='rst_n'):
    return f'''wire {name}_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_{name}_clk_gate (
    .clk({clock}),.rst_n({rst}),.test_en(1'b0),.wake({wake}),
    .gclk({name}_clk),.clock_enabled());
'''


def main():
    src=prepare_source('optimized');changed={}
    def modify(rel,fn):
        p=src/rel;before=p.read_text();after=fn(before);assert before!=after,rel
        p.write_text(after);changed[rel]=dict(before_sha256=hashlib.sha256(before.encode()).hexdigest(),after_sha256=sha(p))

    # The 11 source-clock valid tokens cover the SRAM read, 8 ACC65 metadata
    # boundaries and the two FP32 boundaries.  Drain is independent of output
    # valid signals, so a frozen valid cannot keep a clock on indefinitely.
    def mxe_top(s):
        s=replace(s,'localparam DATA_W  = 32 * 8;', '''// Split the arithmetic clock from the independently clocked reuse banks.
reg [10:0] compute_tokens;
always @(posedge clk or negedge rst_n) begin
    if(!rst_n) compute_tokens <= 11'b0;
    else compute_tokens <= {compute_tokens[9:0],valid_in};
end
wire compute_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_compute_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),
    .wake(valid_in || (|compute_tokens)),.gclk(compute_clk),.clock_enabled());
localparam DATA_W  = 32 * 8;''')
        s=replace(s,') u_mxfp8_4mxe (\n    .clk(clk),',') u_mxfp8_4mxe (\n    .clk(compute_clk),')
        a=s.index('always @(posedge clk) begin\n    meta_pipe[0]')
        b=s.index('\nassign {acc65_row_group',a)
        s=s[:a]+'''reg [9:0] meta_valid_pipe;
always @(posedge compute_clk or negedge rst_n) begin
    if(!rst_n) meta_valid_pipe <= 10'b0;
    else meta_valid_pipe <= {meta_valid_pipe[8:0],valid_in};
end
always @(posedge compute_clk) begin
    if(valid_in) meta_pipe[0] <= {tile_row_group,tile_col_tile,tile_row_valid,tile_col_valid,tile_last};
    for(meta_stage=1;meta_stage<8;meta_stage=meta_stage+1)
        if(meta_valid_pipe[meta_stage-1]) meta_pipe[meta_stage] <= meta_pipe[meta_stage-1];
    if(meta_valid_pipe[7]) fp32_meta_d1 <= meta_pipe[7];
    if(meta_valid_pipe[8]) fp32_meta_d2 <= fp32_meta_d1;
end
'''+s[b:]
        return s
    modify('attention_top/rtl/mxe/array/mxfp8_4mxe_top.v',mxe_top)

    def cache(s):
        s=replace(s,'wire bank0_csb = !(bank0_write || bank0_read);',
                  gate('bank0','clk','bank0_write || bank0_read')+gate('bank1','clk','bank1_write || bank1_read')+'wire bank0_csb = !(bank0_write || bank0_read);')
        s=replace(s,'wire [ADDR_W-1:0] bank0_addr = bank0_write ? wr_addr : rd_addr;',
                  "wire [ADDR_W-1:0] bank0_addr = bank0_write ? wr_addr : bank0_read ? rd_addr : {ADDR_W{1'b0}};")
        s=replace(s,'wire [ADDR_W-1:0] bank1_addr = bank1_write ? wr_addr : rd_addr;',
                  "wire [ADDR_W-1:0] bank1_addr = bank1_write ? wr_addr : bank1_read ? rd_addr : {ADDR_W{1'b0}};")
        for b in (0,1):
            s=replace(s,f') u_bank{b} (\n            .clk(clk),',f') u_bank{b} (\n            .clk(bank{b}_clk),')
            marker=f'            .dout(bank{b}_dout[group*ENTRY_W +: GROUP_W])'
            x=s.index(f') u_bank{b} (');y=s.index(marker,x)
            part=s[x:y];part=replace(part,'.din(group_din)',f".din(bank{b}_write ? group_din : {{GROUP_W{{1'b0}}}})")
            s=s[:x]+part+s[y:]
        return s
    modify('attention_top/rtl/mxe/system/mxfp8_weight_cache.v',cache)

    # Explicit stage gates preserve the existing arithmetic and valid latency.
    def blockdot(s):
        marker='integer k;'
        g=gate('product','clk','valid_in')
        for i in range(4):g+=gate(f'align{i}','clk',f'valid_pipe[{i}]')
        s=replace(s,marker,g+marker)
        s=replace(s,'always @(posedge clk) begin\n    if (valid_in)',
                  'always @(posedge product_clk) begin\n    if (valid_in)')
        s=replace(s,'always @(posedge clk) begin\n    if (valid_pipe[0])',
                  'always @(posedge align0_clk) begin\n    if (valid_pipe[0])')
        for i in (1,2,3):
            s=replace(s,f'    end\n    if (valid_pipe[{i}]) begin',
                      f'    end\nend\nalways @(posedge align{i}_clk) begin\n    if (valid_pipe[{i}]) begin')
        # Isolate front-end decode/multiply while its input beat is invalid.
        for operand in ('a','b'):
            s=replace(s,f'assign data_{operand}_fp8[i] = data_in_{operand}[i*8 +: 8];',
                      f"assign data_{operand}_fp8[i] = valid_in ? data_in_{operand}[i*8 +: 8] : 8'b0;")
        return s
    modify('attention_top/rtl/mxe/blockdot/mxfp8_block_dot_core.v',blockdot)

    def tree(s):
        s=replace(s,'localparam IN_W = 17;',
                  ''.join(gate(f'tree{i}','clk',f'stage{i}_en',"1'b1") for i in range(3))+'localparam IN_W = 17;')
        assert s.count('always @(posedge clk)')==3
        for i in range(3):s=s.replace('always @(posedge clk)',f'always @(posedge tree{i}_clk)',1)
        return s
    modify('attention_top/rtl/mxe/blockdot/wallace_adder_tree.v',tree)

    def accum(s):
        s=replace(s,'wallace_variable_shifter #(',gate('shifter','clk','block_valid_in')+'\nwallace_variable_shifter #(')
        s=replace(s,') shifter (\n    .clk(clk),',') shifter (\n    .clk(shifter_clk),')
        return s
    modify('attention_top/rtl/mxe/accum/mxfp8_stream_accum.v',accum)

    def fp32(s):
        s=replace(s,'lza #(\n',gate('lza','clk','acc_valid_in')+gate('pack','clk','valid_d1')+'\nlza #(\n')
        s=replace(s,') lza_u (\n    .clk(clk),',') lza_u (\n    .clk(lza_clk),')
        s=replace(s,') u_mxfp8_fp32_pack (\n    .clk(clk),',') u_mxfp8_fp32_pack (\n    .clk(pack_clk),')
        return s
    modify('attention_top/rtl/mxe/finalize/mxfp8_fp32_finalizer.v',fp32)

    # Bind all manual gates to the characterized, available SMIC40 ICG cell.
    # Generic low-transparent latch remains the functional simulation model.
    def icg(s):
        return replace(s,'    assign gclk = clk & enable_latch;','''`ifdef SYNTHESIS
    CLKLANAQV0_12TH40 u_icg (.CK(clk),.E(enable_request),.TE(1'b0),.Q(gclk));
`else
    assign gclk = clk & enable_latch;
`endif''')
    modify('rtl/common/encoder_module_clk_gate.sv',icg)
    (ROOT/'optimized/changes.json').write_text(json.dumps(changed,indent=2))
    status('optimized','PREPARED',changed_files=len(changed))


if __name__=='__main__':main()
