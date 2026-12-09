// i2c_sva.sv -- SVA specification checker for i2c_master_top (WISHBONE I2C master).
//
// Bound to i2c_master_top. Internal signals connect by name (bind .*).
// Source tags in comments:
//   DOC  = i2c_specs.pdf (Rev 0.9 text, section given)
//   RTL  = RTL construct in i2c_master_top / byte / bit controller
//
// Reset: the setup script uses wb_rst_i (sync, active high). Asynchronous reset
// arst_i (active at ARST_LVL) also resets the registers, so both are treated as
// reset: assertions are disabled while either is active, and reset values are
// checked in the first cycle after release.

module i2c_sva #(
    parameter ARST_LVL                 = 1'b1,
    parameter [6:0] DEFAULT_SLAVE_ADDR = 7'b111_1110
) (
    // top-level ports
    input logic        wb_clk_i,
    input logic        wb_rst_i,
    input logic        arst_i,
    input logic [2:0]  wb_adr_i,
    input logic [7:0]  wb_dat_i,
    input logic [7:0]  wb_dat_o,
    input logic        wb_we_i,
    input logic        wb_stb_i,
    input logic        wb_cyc_i,
    input logic        wb_ack_o,
    input logic        wb_inta_o,
    input logic        scl_padoen_o,
    input logic        sda_padoen_o,
    // internal signals of i2c_master_top
    input logic [15:0] prer,
    input logic [7:0]  ctr,
    input logic [7:0]  txr,
    input logic [7:0]  rxr,
    input logic [7:0]  cr,
    input logic [7:0]  sr,
    input logic [6:0]  sladr,
    input logic        sta,
    input logic        rd,
    input logic        wr,
    input logic        iack,
    input logic        core_en,
    input logic        ien,
    input logic        rxack,
    input logic        tip,
    input logic        irq_flag,
    input logic        al,
    input logic        slave_mode,
    input logic        i2c_busy,
    input logic        i2c_al,
    input logic        done,
    input logic        slave_done,
    input logic        slave_dat_req,
    input logic        slave_dat_avail
);

    // ------------------------------------------------------------------
    // Auxiliary logic (combinational, no state)
    // ------------------------------------------------------------------
    wire arst_act = (arst_i == ARST_LVL);          // asynchronous reset active
    wire rst_act  = wb_rst_i | arst_act;           // any reset active
    wire wacc     = wb_we_i & wb_ack_o;            // == RTL wb_wacc: bus write accepted this cycle
    // events that set the interrupt flag (RTL: irq_flag set term)
    wire ev_if    = done | i2c_al | slave_done | slave_dat_req | slave_dat_avail;

    default clocking @(posedge wb_clk_i); endclocking
    default disable iff (rst_act);

    // ==================================================================
    // 1. WISHBONE handshake
    // ==================================================================

    // DOC 2.2: all outputs registered, "each access takes 2 clock cycles".
    // RTL: ack is a one-cycle pulse, wb_ack_o <= cyc & stb & ~ack.
    // Ack is never high in two consecutive cycles.
    a_wb_ack_pulse: assert property (wb_ack_o |=> !wb_ack_o);

    // DOC 2.2: a request is acknowledged one clock later (2-cycle access).
    // RTL: wb_ack_o <= cyc & stb & ~ack; with ack low, ack rises next cycle.
    a_wb_ack_latency: assert property (wb_cyc_i && wb_stb_i && !wb_ack_o |=> wb_ack_o);

    // RTL: ack is only ever set from a request in the previous cycle.
    a_wb_ack_needs_req: assert property (wb_ack_o |-> $past(wb_cyc_i && wb_stb_i));

    // ==================================================================
    // 2. Register read-back (DOC 3.1 register map; RTL for undocumented 5..7)
    //    wb_dat_o is a registered mux of wb_adr_i: value presented in the
    //    cycle after an address is applied equals that register's value.
    // ==================================================================

    // DOC 3.1: PRERlo at 0x00.
    a_rd_prer_lo: assert property (wb_adr_i == 3'd0 |=> wb_dat_o == $past(prer[7:0]));
    // DOC 3.1: PRERhi at 0x01.
    a_rd_prer_hi: assert property (wb_adr_i == 3'd1 |=> wb_dat_o == $past(prer[15:8]));
    // DOC 3.1: CTR at 0x02.
    a_rd_ctr:     assert property (wb_adr_i == 3'd2 |=> wb_dat_o == $past(ctr));
    // DOC 3.1: RXR at 0x03 (read side of the same address as TXR).
    a_rd_rxr:     assert property (wb_adr_i == 3'd3 |=> wb_dat_o == $past(rxr));
    // DOC 3.1: SR at 0x04 (read side of the same address as CR).
    a_rd_sr:      assert property (wb_adr_i == 3'd4 |=> wb_dat_o == $past(sr));
    // RTL (not in DOC 3.1): address 5 is a debug read of TXR.
    a_rd_txr_dbg: assert property (wb_adr_i == 3'd5 |=> wb_dat_o == $past(txr));
    // RTL (not in DOC 3.1): address 6 is a debug read of CR.
    a_rd_cr_dbg:  assert property (wb_adr_i == 3'd6 |=> wb_dat_o == $past(cr));
    // RTL (not in DOC 3.1): address 7 is the slave address register, bit 7 = 0.
    a_rd_sladr:   assert property (wb_adr_i == 3'd7 |=> wb_dat_o == {1'b0, $past(sladr)});

    // ==================================================================
    // 3. Register writes and hold (DOC 3.2; RTL write decode)
    // ==================================================================

    // DOC 3.2.1: a write to PRERlo sets the low byte; PRERhi is unchanged.
    a_wr_prer_lo: assert property (
        wacc && wb_adr_i == 3'd0 |=> prer[7:0] == $past(wb_dat_i) && $stable(prer[15:8]));
    // DOC 3.2.1: a write to PRERhi sets the high byte; PRERlo is unchanged.
    a_wr_prer_hi: assert property (
        wacc && wb_adr_i == 3'd1 |=> prer[15:8] == $past(wb_dat_i) && $stable(prer[7:0]));
    // DOC 3.2.2: a write to CTR stores the written value.
    a_wr_ctr:     assert property (wacc && wb_adr_i == 3'd2 |=> ctr == $past(wb_dat_i));
    // DOC 3.2.3: a write to TXR (address 3) stores the written value.
    a_wr_txr:     assert property (wacc && wb_adr_i == 3'd3 |=> txr == $past(wb_dat_i));
    // RTL: a write to address 7 stores the low 7 bits in the slave address register.
    a_wr_sladr:   assert property (wacc && wb_adr_i == 3'd7 |=> sladr == $past(wb_dat_i[6:0]));

    // RTL write decode: prer, ctr, txr, sladr change only on a write to their address
    // (or reset, which is excluded by disable iff). Hold in every other cycle.
    a_hold_prer:  assert property (!(wacc && (wb_adr_i == 3'd0 || wb_adr_i == 3'd1)) |=> $stable(prer));
    a_hold_ctr:   assert property (!(wacc && wb_adr_i == 3'd2) |=> $stable(ctr));
    a_hold_txr:   assert property (!(wacc && wb_adr_i == 3'd3) |=> $stable(txr));
    a_hold_sladr: assert property (!(wacc && wb_adr_i == 3'd7) |=> $stable(sladr));

    // ==================================================================
    // 4. Reset values (DOC 3.2.x "Reset value"; RTL reset branch)
    //    Checked in the first cycle after reset is released.
    // ==================================================================

    // DOC 3.2.1: PRER resets to 0xFFFF.
    a_rv_prer:   assert property ($past(rst_act) |-> prer == 16'hFFFF);
    // DOC 3.2.2: CTR resets to 0x00.
    a_rv_ctr:    assert property ($past(rst_act) |-> ctr == 8'h00);
    // DOC 3.2.3: TXR resets to 0x00.
    a_rv_txr:    assert property ($past(rst_act) |-> txr == 8'h00);
    // RTL: slave address register resets to the DEFAULT_SLAVE_ADDR parameter.
    a_rv_sladr:  assert property ($past(rst_act) |-> sladr == DEFAULT_SLAVE_ADDR);
    // DOC 3.2.5: CR resets to 0x00.
    a_rv_cr:     assert property ($past(rst_act) |-> cr == 8'h00);
    // DOC 3.2.6 / RTL status block: RxACK, BUSY, AL, TIP, IF, INTA and slave_mode reset to 0.
    a_rv_status: assert property ($past(rst_act) |->
        !rxack && !i2c_busy && !al && !tip && !irq_flag && !wb_inta_o && !slave_mode);
    // RTL: SCL and SDA output enables (active low) are released after reset.
    a_rv_padoen: assert property ($past(rst_act) |-> (scl_padoen_o && sda_padoen_o));

    // ==================================================================
    // 5. Command register (DOC 3.2.5; RTL cr block)
    // ==================================================================

    // DOC 3.2.2 / RTL: a bus write to CR is accepted only when the core is enabled (EN = CTR[7]).
    a_cr_write_en:  assert property (wacc && wb_adr_i == 3'd4 && core_en |=> cr == $past(wb_dat_i));
    // DOC 3.2.2: "The core responds to new commands only when the EN bit is set."
    // RTL: with EN clear, a write to CR is ignored and CR holds.
    a_cr_write_dis: assert property (wacc && wb_adr_i == 3'd4 && !core_en |=> $stable(cr));

    // RTL: CR[7:4] change only on a bus write (handled above) or on done/arbitration lost.
    a_cr_hold:     assert property (!wacc && !(done || i2c_al) |=> $stable(cr[7:3]));
    // RTL: the ACK bit (CR[3]) holds until the next CR write.
    a_cr_ack_hold: assert property (!wacc |=> $stable(cr[3]));

    // DOC 3.2.5: IACK (bit 0) and the reserved bits 2:1 are automatically cleared
    // in every cycle without a bus write.
    a_cr_autoclear: assert property (!wacc |=> !cr[2] && !cr[1] && !cr[0]);

    // DOC 3.2.5: STA, STO, RD, WR are cleared automatically when the command is done
    // or arbitration is lost.
    a_cr_cmd_clear: assert property (
        !wacc && (done || i2c_al) |=> !cr[7] && !cr[6] && !cr[5] && !cr[4]);

    // ==================================================================
    // 6. Interrupt flag IF and interrupt output INTA (DOC 3.2.6, 4.2.3)
    // ==================================================================

    // DOC 3.2.6: IACK clears a pending interrupt (IF) in the next cycle.
    a_if_iack_clear: assert property (iack |=> !irq_flag);
    // DOC 3.2.6: IF is set when a byte transfer completes or arbitration is lost
    // (RTL also sets it on slave-mode events). Set unless IACK is in the same cycle.
    a_if_set:        assert property (ev_if && !iack |=> irq_flag);
    // RTL: IF stays set until IACK clears it.
    a_if_hold:       assert property (irq_flag && !iack |=> irq_flag);
    // RTL: IF can only rise in a cycle with an event.
    a_if_rise_event: assert property (!irq_flag && !ev_if |=> !irq_flag);

    // DOC 3.2.2 / 3.2.6: the interrupt output asserts when IF is pending and IEN is set.
    // RTL: wb_inta_o <= irq_flag && ien (registered).
    a_inta_on:  assert property (irq_flag && ien |=> wb_inta_o);
    // DOC 3.2.2: "When set to '0', interrupt is disabled." RTL: no interrupt without IEN.
    a_inta_off: assert property (!(irq_flag && ien) |=> !wb_inta_o);

    // ==================================================================
    // 7. TIP (transfer in progress) (DOC 3.2.6, 4.2.3)
    // ==================================================================

    // RTL: tip <= rd | wr. A RD or WR command bit makes TIP high in the next cycle.
    a_tip_set: assert property ((rd || wr) |=> tip);
    // DOC 4.2.3: when the transfer is done, TIP is reset. The command bits clear at
    // done (no bus write that cycle), and TIP follows them one cycle later.
    a_tip_clear: assert property (done && (rd || wr) && !wacc |=> tip ##1 !tip);

    // ==================================================================
    // 8. Arbitration lost AL (DOC 3.2.6, 4.3)
    // ==================================================================

    // DOC 3.2.6: AL is set when arbitration is lost.
    a_al_set:   assert property (i2c_al |=> al);
    // RTL: AL is held until a START command is issued.
    a_al_hold:  assert property (al && !sta |=> al);
    // RTL: a START command clears AL (unless arbitration is lost again in the same cycle).
    a_al_clear: assert property (sta && !i2c_al |=> !al);

    // ==================================================================
    // 9. Slave mode status (RTL: slave_mode is updated only on done)
    // ==================================================================
    a_slave_mode_hold: assert property (!done |=> $stable(slave_mode));

endmodule

// Bind to the design's top module. Design parameters are passed through.
bind i2c_master_top i2c_sva #(
    .ARST_LVL(ARST_LVL),
    .DEFAULT_SLAVE_ADDR(DEFAULT_SLAVE_ADDR)
) u_i2c_sva (.*);
