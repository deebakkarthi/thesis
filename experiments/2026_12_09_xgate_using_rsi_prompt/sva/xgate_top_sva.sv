// -----------------------------------------------------------------------------
// xgate_top_sva : WISHBONE-slave / host-register domain checker (wbs_clk_i)
//
// Reset: the design's asynchronous reset is arst_i at level ARST_LVL
// (spec 3.1 / 8: async_rst_b = arst_i ^ ARST_LVL), i.e. active while
// async_rst_b == 0.  All assertions are disabled while it is active.
// wbs_rst_i is an ordinary (synchronous reset) input and is accounted for.
//
// Wait-state timing below is for the default SINGLE_CYCLE = 0.
// -----------------------------------------------------------------------------
module xgate_top_sva #(
  parameter ARST_LVL      = 1'b0,
  parameter DWIDTH        = 16,
  parameter SINGLE_CYCLE  = 1'b0,
  parameter MAX_CHANNEL   = 127,
  parameter WB_RD_DEFAULT = 0
) (
  input logic                   wbs_clk_i,
  input logic                   async_rst_b,
  input logic                   wbs_rst_i,
  input logic [6:1]             wbs_adr_i,
  input logic [DWIDTH-1:0]      wbs_dat_i,
  input logic                   wbs_we_i,
  input logic                   wbs_stb_i,
  input logic                   wbs_cyc_i,
  input logic [1:0]             wbs_sel_i,
  input logic [DWIDTH-1:0]      wbs_dat_o,
  input logic                   wbs_ack_o,
  input logic                   wbs_err_o,
  // xgate_regs state
  input logic                   xge,
  input logic                   xgfrz,
  input logic                   xgdbg_set,
  input logic                   xgdbg_clear,
  input logic                   xgfact,
  input logic                   xgss,
  input logic                   xgsweif_c,
  input logic                   xgie,
  input logic                   brk_irq_ena,
  input logic [15:1]            xgvbr,
  input logic [7:0]             xgswt,
  input logic                   clear_xgif_7,
  input logic                   clear_xgif_6,
  input logic                   clear_xgif_5,
  input logic                   clear_xgif_4,
  input logic                   clear_xgif_3,
  input logic                   clear_xgif_2,
  input logic                   clear_xgif_1,
  input logic                   clear_xgif_0,
  input logic [15:0]            clear_xgif_data,
  input logic [127:1]           irq_bypass,
  input logic [MAX_CHANNEL:1]   chan_bypass,
  // interrupt front end
  input logic [MAX_CHANNEL:1]   chan_req_i,
  input logic [MAX_CHANNEL:1]   xgif,
  input logic [127:1]           xgif_status,
  input logic [6:0]             int_req,
  // RISC-side state visible through the register map
  input logic [6:0]             xgchid,
  input logic [15:0]            xgr1,
  input logic [15:0]            xgr2,
  input logic [15:0]            xgr3,
  input logic [15:0]            xgr4,
  input logic [15:0]            xgr5,
  input logic [15:0]            xgr6,
  input logic [15:0]            xgr7,
  input logic [15:0]            xgate_address,
  input logic                   negative_flag,
  input logic                   zero_flag,
  input logic                   overflow_flag,
  input logic                   carry_flag,
  input logic [7:0]             host_semap,
  input logic                   debug_active,
  input logic                   xg_sw_irq,
  input logic                   debug_ack
);

  default clocking @(posedge wbs_clk_i); endclocking
  default disable iff (!async_rst_b);

  // Default read-bus value, truncated to the bus width exactly as the RTL does.
  localparam [DWIDTH-1:0] RD_DFLT = {DWIDTH{WB_RD_DEFAULT}};

  // ---------------------------------------------------------------------------
  // Auxiliary logic
  // ---------------------------------------------------------------------------
  // Address presented in the previous cycle: in the acknowledge cycle of a
  // wait-state access this is the address of the access (first cycle).
  logic [6:1] adr_q;
  always_ff @(posedge wbs_clk_i or negedge async_rst_b)
    if (!async_rst_b) adr_q <= '0;
    else              adr_q <= wbs_adr_i;

  wire ms     = wbs_cyc_i && wbs_stb_i;              // module selected
  wire rd_ack = wbs_ack_o && !wbs_we_i;               // read data phase
  wire wr     = wbs_ack_o && wbs_we_i && !wbs_rst_i;  // effective register write
  wire wr_mctl = wr && (adr_q == 6'h00) && (wbs_sel_i == 2'b11);

  wire [7:0] clr = {clear_xgif_7, clear_xgif_6, clear_xgif_5, clear_xgif_4,
                    clear_xgif_3, clear_xgif_2, clear_xgif_1, clear_xgif_0};

  wire [127:0] st_w = {xgif_status, 1'b0};   // XGIF bank words (bit 0 unused)
  wire [127:0] bp_w = {irq_bypass, 1'b0};    // IRQ_BP bank words (bit 0 unused)

  wire [MAX_CHANNEL:0] ena_req = {chan_req_i & ~chan_bypass, 1'b0};

  wire [15:0] xr [1:7];
  assign xr[1] = xgr1; assign xr[2] = xgr2; assign xr[3] = xgr3;
  assign xr[4] = xgr4; assign xr[5] = xgr5; assign xr[6] = xgr6;
  assign xr[7] = xgr7;

  // ===========================================================================
  // Reset values (spec 5.3) -- first cycle after async reset release
  // ===========================================================================
  // spec 5.3 / RTL reset branch: control flops are cleared.  The XGMCTL
  // brk_irq_ena bit is not checked: PDF (0004h) and RTL (0) disagree (spec 9).
  a_rst_mctl: assert property ($past(!async_rst_b) |->
      !xge && !xgfrz && !xgdbg_set && !xgdbg_clear && !xgss && !xgfact &&
      !xgsweif_c && !xgie);
  // spec 5.3: XGVBR resets to FE00h.
  a_rst_xgvbr: assert property ($past(!async_rst_b) |-> {xgvbr, 1'b0} == 16'hFE00);
  // spec 5.3: XGSWT resets to zero.
  a_rst_xgswt: assert property ($past(!async_rst_b) |-> xgswt == 8'h00);
  // spec 5.3 / 9: IRQ_BP* reset to all ones (all channels bypassed).
  a_rst_bypass: assert property ($past(!async_rst_b) |-> &irq_bypass[MAX_CHANNEL:1]);
  // RTL clear-strobe registers: no XGIF clear pending after reset.
  a_rst_clr: assert property ($past(!async_rst_b) |-> clr == 8'h00 && clear_xgif_data == 16'h0);
  // Wait-state flop is cleared by reset: no response in the first cycle.
  a_rst_bus: assert property ($past(!async_rst_b) |-> !wbs_ack_o && !wbs_err_o);

  // ===========================================================================
  // Synchronous reset wbs_rst_i (spec 8: register re-initialisation)
  // ===========================================================================
  a_srst_mctl: assert property (wbs_rst_i |=>
      !xge && !xgfrz && !xgdbg_set && !xgdbg_clear && !xgss && !xgfact &&
      !brk_irq_ena && !xgsweif_c && !xgie);
  a_srst_xgvbr: assert property (wbs_rst_i |=> {xgvbr, 1'b0} == 16'hFE00);
  a_srst_xgswt: assert property (wbs_rst_i |=> xgswt == 8'h00);
  a_srst_bypass: assert property (wbs_rst_i |=> &irq_bypass[MAX_CHANNEL:1]);
  a_srst_clr: assert property (wbs_rst_i |=> clr == 8'h00 && clear_xgif_data == 16'h0);
  a_srst_bus: assert property (wbs_rst_i |=> !wbs_ack_o && !wbs_err_o);

  // ===========================================================================
  // WISHBONE slave timing (spec 6.3, SINGLE_CYCLE = 0)
  // ===========================================================================
  generate if (SINGLE_CYCLE == 1'b0) begin : g_wait_state
    // spec 6.3: a new access (selected, no response pending) is answered in
    // the next cycle: ack if still selected, err if the master dropped select.
    a_wb_response: assert property (ms && !wbs_ack_o && !wbs_rst_i |=>
        (wbs_ack_o == (wbs_cyc_i && wbs_stb_i)) && (wbs_err_o == !(wbs_cyc_i && wbs_stb_i)));
    // spec 6.3: ack is only given in the second cycle of a selected access.
    a_wb_ack_cause: assert property (wbs_ack_o |->
        ms && $past(ms) && !$past(wbs_rst_i) && !$past(wbs_ack_o) && !$past(wbs_err_o));
    // spec 6.3: err means select was lost during the wait state.
    a_wb_err_cause: assert property (wbs_err_o |->
        !ms && $past(ms) && !$past(wbs_rst_i) && !$past(wbs_ack_o) && !$past(wbs_err_o));
    // RTL comment "back to back accesses not possible": a response cycle is
    // always followed by a cycle without response.
    a_wb_no_b2b: assert property (wbs_ack_o || wbs_err_o |=> !wbs_ack_o && !wbs_err_o);
    // ack and err are mutually exclusive.
    a_wb_ack_err_excl: assert property (!(wbs_ack_o && wbs_err_o));
    // Without a select there is never an ack.
    a_wb_ack_needs_sel: assert property (!ms |-> !wbs_ack_o);
  end endgenerate

  // ===========================================================================
  // Read data (spec 5.1 register map, read mux)
  // ===========================================================================
  // When no read is being performed the bus shows the default value.
  a_rd_idle: assert property (!(ms && !wbs_we_i) |-> wbs_dat_o == RD_DFLT);

  // XGMCTL read-back: {XGE, XGFRZ, XGDBG, 0, XGFACT, XGBRKIE, XGSWEIF, XGIE}
  a_rd_xgmctl: assert property (rd_ack && adr_q == 6'h00 |-> wbs_dat_o ==
      ({8'h00, xge, xgfrz, debug_active, 1'b0, xgfact, brk_irq_ena, xg_sw_irq, xgie} | RD_DFLT));
  // XGCHID read-back: active channel ID.
  a_rd_xgchid: assert property (rd_ack && adr_q == 6'h01 |-> wbs_dat_o == ({9'h0, xgchid} | RD_DFLT));
  // XGVBR read-back, bit 0 reads zero.
  a_rd_xgvbr: assert property (rd_ack && adr_q == 6'h04 |-> wbs_dat_o == ({xgvbr, 1'b0} | RD_DFLT));
  // XGSWT read-back.
  a_rd_xgswt: assert property (rd_ack && adr_q == 6'h0D |-> wbs_dat_o == ({8'h00, xgswt} | RD_DFLT));
  // spec 5.2 XGSEM: low byte reflects host semaphore ownership.
  a_rd_xgsem: assert property (rd_ack && adr_q == 6'h0E |-> wbs_dat_o == ({8'h00, host_semap} | RD_DFLT));
  // XGCCR read-back: {N, Z, V, C}.
  a_rd_xgccr: assert property (rd_ack && adr_q == 6'h10 |-> wbs_dat_o ==
      ({12'h000, negative_flag, zero_flag, overflow_flag, carry_flag} | RD_DFLT));
  // XGPC read-back shows the RISC memory address (program counter when the
  // core is not performing a data access).
  a_rd_xgpc: assert property (rd_ack && adr_q == 6'h11 |-> wbs_dat_o == (xgate_address | RD_DFLT));
  // Reserved locations (0x04, 0x06, 0x1E, 0x24 = XGR0) read as zero.
  a_rd_reserved: assert property (rd_ack && (adr_q inside {6'h02, 6'h03, 6'h0F, 6'h12})
      |-> wbs_dat_o == RD_DFLT);
  // Unmapped addresses read the default value.
  a_rd_unmapped: assert property (rd_ack && ((adr_q >= 6'h1A && adr_q <= 6'h1F) || adr_q >= 6'h28)
      |-> wbs_dat_o == RD_DFLT);

  genvar gi;
  generate
    for (gi = 1; gi <= 7; gi++) begin : g_rd_xgr
      // XGR1..XGR7 at word addresses 0x13..0x19.
      a_rd_xgr: assert property (rd_ack && adr_q == 6'(8'h12 + gi) |-> wbs_dat_o == (xr[gi] | RD_DFLT));
    end
    for (gi = 0; gi < 8; gi++) begin : g_bank
      // XGIF_n at word address 0x0C - n; bank 0 bit 0 reads zero.
      a_rd_xgif: assert property (rd_ack && adr_q == 6'(12 - gi) |-> wbs_dat_o == (st_w[16*gi +: 16] | RD_DFLT));
      // IRQ_BPn at word address 0x20 + n; bank 0 bit 0 reads zero.
      a_rd_irqbp: assert property (rd_ack && adr_q == 6'(32 + gi) |-> wbs_dat_o == (bp_w[16*gi +: 16] | RD_DFLT));

      // ---- XGIF write-one-to-clear strobes (spec 5.2 XGIF) ----
      // A write to XGIF_n (any lane) produces the bank-n clear strobe next cycle.
      a_xgif_clr_set: assert property (wr && adr_q == 6'(12 - gi) && |wbs_sel_i |=> clr[gi]);
      // The clear strobe only results from such a write.
      a_xgif_clr_cause: assert property (clr[gi] |-> $past(wr && adr_q == 6'(12 - gi) && |wbs_sel_i));

      // ---- IRQ_BP byte-lane writes (spec 5.2 IRQ_BP) ----
      // Low lane written -> bits [7:0] of bank n take the written data.
      a_bp_wr_lo: assert property (wr && adr_q == 6'(32 + gi) && wbs_sel_i[0] |=>
          ((bp_w[16*gi +: 8] ^ $past(wbs_dat_i[7:0])) & ((gi == 0) ? 8'hFE : 8'hFF)) == 8'h00);
      // High lane written -> bits [15:8] of bank n take the written data.
      a_bp_wr_hi: assert property (wr && adr_q == 6'(32 + gi) && wbs_sel_i[1] |=>
          bp_w[16*gi + 8 +: 8] == $past(wbs_dat_i[15:8]));
      // A lane holds when it is not written and no sync reset occurs.
      a_bp_hold_lo: assert property (!wbs_rst_i && !(wr && adr_q == 6'(32 + gi) && wbs_sel_i[0]) |=>
          $stable(bp_w[16*gi +: 8]));
      a_bp_hold_hi: assert property (!wbs_rst_i && !(wr && adr_q == 6'(32 + gi) && wbs_sel_i[1]) |=>
          $stable(bp_w[16*gi + 8 +: 8]));
    end
  endgenerate

  // ===========================================================================
  // XGIF clear strobes / data (xgate_regs clear decode)
  // ===========================================================================
  // Only one bank is cleared at a time (unique address decode).
  a_clr_onehot: assert property ($onehot0(clr));
  // The clear data carries the written byte lanes (unwritten lane = 0).
  a_clr_data: assert property (|clr |-> clear_xgif_data ==
      $past({(wbs_sel_i[1] ? wbs_dat_i[15:8] : 8'h00), (wbs_sel_i[0] ? wbs_dat_i[7:0] : 8'h00)}));
  // No clear strobe -> clear data is zero.
  a_clr_data_zero: assert property (clr == 8'h00 |-> clear_xgif_data == 16'h0);
  // A clear strobe lasts one cycle.
  a_clr_pulse: assert property (|clr |=> clr == 8'h00);

  // ===========================================================================
  // XGMCTL (spec 5.2: mask/data, full-word writes only)
  // ===========================================================================
  // Mask bit set -> the corresponding control bit takes the data bit.
  a_mctl_xge_wr:    assert property (wr_mctl && wbs_dat_i[15] |=> xge         == $past(wbs_dat_i[7]));
  a_mctl_xgfrz_wr:  assert property (wr_mctl && wbs_dat_i[14] |=> xgfrz       == $past(wbs_dat_i[6]));
  a_mctl_xgfact_wr: assert property (wr_mctl && wbs_dat_i[11] |=> xgfact      == $past(wbs_dat_i[3]));
  a_mctl_brkie_wr:  assert property (wr_mctl && wbs_dat_i[10] |=> brk_irq_ena == $past(wbs_dat_i[2]));
  a_mctl_xgie_wr:   assert property (wr_mctl && wbs_dat_i[8]  |=> xgie        == $past(wbs_dat_i[0]));
  // Otherwise (mask bit clear, byte write, other address, no write) it holds.
  a_mctl_xge_hold:    assert property (!wbs_rst_i && !(wr_mctl && wbs_dat_i[15]) |=> $stable(xge));
  a_mctl_xgfrz_hold:  assert property (!wbs_rst_i && !(wr_mctl && wbs_dat_i[14]) |=> $stable(xgfrz));
  a_mctl_xgfact_hold: assert property (!wbs_rst_i && !(wr_mctl && wbs_dat_i[11]) |=> $stable(xgfact));
  a_mctl_brkie_hold:  assert property (!wbs_rst_i && !(wr_mctl && wbs_dat_i[10]) |=> $stable(brk_irq_ena));
  a_mctl_xgie_hold:   assert property (!wbs_rst_i && !(wr_mctl && wbs_dat_i[8])  |=> $stable(xgie));

  // XGSS: single-step request is a one-cycle pulse caused by mask+data bit 12/4.
  a_xgss_set:   assert property (wr_mctl && wbs_dat_i[12] && wbs_dat_i[4] |=> xgss);
  a_xgss_cause: assert property (xgss |-> $past(wr_mctl && wbs_dat_i[12] && wbs_dat_i[4]));
  a_xgss_pulse: assert property (xgss |=> !xgss);
  // XGSWEIF clear: one-cycle pulse caused by mask+data bit 9/1.
  a_sweifc_set:   assert property (wr_mctl && wbs_dat_i[9] && wbs_dat_i[1] |=> xgsweif_c);
  a_sweifc_cause: assert property (xgsweif_c |-> $past(wr_mctl && wbs_dat_i[9] && wbs_dat_i[1]));
  a_sweifc_pulse: assert property (xgsweif_c |=> !xgsweif_c);
  // XGDBG clear: one-cycle pulse caused by mask bit 13 with data bit 5 = 0.
  a_dbgclr_set:   assert property (wr_mctl && wbs_dat_i[13] && !wbs_dat_i[5] |=> xgdbg_clear);
  a_dbgclr_cause: assert property (xgdbg_clear |-> $past(wr_mctl && wbs_dat_i[13] && !wbs_dat_i[5]));
  a_dbgclr_pulse: assert property (xgdbg_clear |=> !xgdbg_clear);
  // XGDBG set request: set by mask 13 + data 5, held until the RISC core
  // acknowledges debug entry (debug_ack), dropped by any other XGMCTL write.
  a_dbgset_set:   assert property (wr_mctl && wbs_dat_i[13] && wbs_dat_i[5] |=> xgdbg_set);
  a_dbgset_rise:  assert property ($rose(xgdbg_set) |-> $past(wr_mctl && wbs_dat_i[13] && wbs_dat_i[5]));
  a_dbgset_hold:  assert property (xgdbg_set && !debug_ack && !wbs_rst_i && !wr_mctl |=> xgdbg_set);
  a_dbgset_ack:   assert property (xgdbg_set && debug_ack && !wr_mctl |=> !xgdbg_set);
  a_dbgset_other: assert property (wr_mctl && !(wbs_dat_i[13] && wbs_dat_i[5]) |=> !xgdbg_set);
  // Debug set and clear requests are never active together.
  a_dbg_excl: assert property (!(xgdbg_set && xgdbg_clear));

  // ===========================================================================
  // XGVBR (spec 5.2: byte-lane writable, update blocked while XGE = 1)
  // ===========================================================================
  a_vbr_wr_hi: assert property (wr && adr_q == 6'h04 && wbs_sel_i[1] && !xge |=>
      xgvbr[15:8] == $past(wbs_dat_i[15:8]));
  a_vbr_wr_lo: assert property (wr && adr_q == 6'h04 && wbs_sel_i[0] && !xge |=>
      xgvbr[7:1] == $past(wbs_dat_i[7:1]));
  a_vbr_hold_hi: assert property (!wbs_rst_i && !(wr && adr_q == 6'h04 && wbs_sel_i[1] && !xge) |=>
      $stable(xgvbr[15:8]));
  a_vbr_hold_lo: assert property (!wbs_rst_i && !(wr && adr_q == 6'h04 && wbs_sel_i[0] && !xge) |=>
      $stable(xgvbr[7:1]));
  // spec 5.2: while XGE = 1 the vector base cannot change (except sync reset).
  a_vbr_locked: assert property (xge && !wbs_rst_i |=> $stable(xgvbr));

  // ===========================================================================
  // XGSWT (spec 5.2: new = (mask & data) | (~mask & old), full-word writes)
  // ===========================================================================
  a_swt_wr: assert property (wr && adr_q == 6'h0D && wbs_sel_i == 2'b11 |=>
      xgswt == $past((wbs_dat_i[15:8] & wbs_dat_i[7:0]) | (~wbs_dat_i[15:8] & xgswt)));
  a_swt_hold: assert property (!wbs_rst_i && !(wr && adr_q == 6'h0D && wbs_sel_i == 2'b11) |=>
      $stable(xgswt));

  // ===========================================================================
  // Interrupt front end (spec 4.3)
  // ===========================================================================
  // Bypassed channels forward chan_req_i directly to xgif.
  a_xgif_bypass: assert property (((xgif ^ chan_req_i) & chan_bypass) == '0);
  // Non-bypassed channels show the RISC-generated flag.
  a_xgif_risc: assert property (((xgif ^ xgif_status[MAX_CHANNEL:1]) & ~chan_bypass) == '0);
  // int_req is zero exactly when no non-bypassed request is active.
  a_intreq_zero: assert property ((int_req == 7'd0) == (ena_req == '0));
  // A non-zero int_req names an active, non-bypassed channel ...
  a_intreq_valid: assert property (int_req != 7'd0 |-> ena_req[int_req]);
  // ... and no lower-numbered channel is active (lowest index wins).
  a_intreq_lowest: assert property ((ena_req & ((({{MAX_CHANNEL{1'b0}}, 1'b1}) << int_req) - 1'b1)) == '0);
  // spec 3.3 / 4.7: the software-error interrupt is gated by XGIE.
  a_swirq_gate: assert property (!xgie |-> !xg_sw_irq);

endmodule

bind xgate_top xgate_top_sva #(
  .ARST_LVL(ARST_LVL), .DWIDTH(DWIDTH), .SINGLE_CYCLE(SINGLE_CYCLE),
  .MAX_CHANNEL(MAX_CHANNEL), .WB_RD_DEFAULT(WB_RD_DEFAULT)
) u_xgate_top_sva (.*);
