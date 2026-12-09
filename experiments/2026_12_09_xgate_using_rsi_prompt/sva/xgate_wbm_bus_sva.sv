// -----------------------------------------------------------------------------
// xgate_wbm_bus_sva : WISHBONE master adapter checker (risc_clk)
// Reset: async_rst_b = arst_i ^ ARST_LVL (spec 8).
// -----------------------------------------------------------------------------
module xgate_wbm_bus_sva #(
  parameter ARST_LVL = 1'b0,
  parameter DWIDTH   = 16
) (
  input logic              risc_clk,
  input logic              async_rst_b,
  input logic [DWIDTH-1:0] wbm_dat_o,
  input logic              wbm_we_o,
  input logic              wbm_stb_o,
  input logic              wbm_cyc_o,
  input logic [1:0]        wbm_sel_o,
  input logic [15:0]       wbm_adr_o,
  input logic              wbm_ack_i,
  input logic              xge,
  input logic              single_step,
  input logic              ss_mem_req,
  input logic              ss_mem_ack
);

  default clocking @(posedge risc_clk); endclocking
  default disable iff (!async_rst_b);

  // Reset: no single-step request pending.
  a_rst_ssreq: assert property ($past(!async_rst_b) |-> !ss_mem_req);

  // WISHBONE: strobe and cycle are always asserted together.
  a_cyc_stb: assert property (wbm_cyc_o == wbm_stb_o);
  // spec 4.2 / 6.4: the master bus is only used while XGATE is enabled.
  a_no_bus_disabled: assert property (!xge |-> !wbm_cyc_o);
  // A write always has at least one byte lane selected, a read none.
  a_we_sel: assert property (wbm_we_o == (wbm_sel_o != 2'b00));
  // An enabled write is always part of a bus cycle.
  a_we_cyc: assert property (wbm_we_o && xge |-> wbm_cyc_o);
  // Write data is zero when not writing.
  a_dat_idle: assert property (!wbm_we_o |-> wbm_dat_o == '0);
  // Byte write: the lane is chosen by the address LSB (bit 0 = 1 -> high lane).
  a_byte_lane: assert property (wbm_we_o && wbm_sel_o != 2'b11 |->
      wbm_sel_o == {wbm_adr_o[0], !wbm_adr_o[0]});

  // spec 6.4 single-step memory handshake (ss_mem_req / ss_mem_ack)
  a_ss_req_set:  assert property (single_step && xge && !wbm_ack_i |=> ss_mem_req);
  a_ss_req_keep: assert property (ss_mem_req && xge && !wbm_ack_i |=> ss_mem_req);
  a_ss_req_done: assert property (wbm_ack_i || !xge |=> !ss_mem_req);
  a_ss_req_idle: assert property (!ss_mem_req && !single_step |=> !ss_mem_req);
  // A pending single-step request holds the bus.
  a_ss_req_bus:  assert property (ss_mem_req && xge |-> wbm_cyc_o && wbm_stb_o);
  // The single-step grant completes the request: it never lasts two cycles.
  a_ss_ack_pulse: assert property (ss_mem_ack |=> !ss_mem_ack);

endmodule

bind xgate_wbm_bus xgate_wbm_bus_sva #(.ARST_LVL(ARST_LVL), .DWIDTH(DWIDTH)) u_xgate_wbm_bus_sva (.*);
