// SVA checker for i2c_master_top (WISHBONE I2C master/slave controller).
// Behaviour list: reset values; register write/read-back; hold of each register;
// command register special update; status bits; irq flag / inta; wb_ack_o; pad outputs.
module i2c_sva (
  input        wb_clk_i, wb_rst_i, arst_i,
  input [2:0]  wb_adr_i,
  input [7:0]  wb_dat_i, wb_dat_o,
  input        wb_we_i, wb_stb_i, wb_cyc_i, wb_ack_o, wb_inta_o,
  input        scl_pad_o, sda_pad_o,
  input [15:0] prer,
  input [7:0]  ctr, txr, rxr, cr, sr,
  input [6:0]  sladr,
  input        done, slave_done, core_en, ien, slave_dat_req, slave_dat_avail,
  input        rxack, tip, irq_flag, i2c_busy, i2c_al, al, slave_mode, slave_act,
  input        irxack, sta, rd, wr, iack, wb_wacc
);
  default clocking @(posedge wb_clk_i); endclocking
  default disable iff (wb_rst_i);

  // wb_wacc is the design's write-access strobe (we & ack); arst_i is an
  // asynchronous reset of the registers, so every register property excludes it.
  wire na = !arst_i;
  wire cmd_wr = wb_wacc && (wb_adr_i == 3'b100) && core_en;

  // ---------------- wb_ack_o ----------------
  // RTL: ack register. A bus cycle is acknowledged one clock later, never two in a row.
  a_ack_set:  assert property ((wb_cyc_i && wb_stb_i && !wb_ack_o) |=> wb_ack_o);
  a_ack_clr:  assert property (!(wb_cyc_i && wb_stb_i && !wb_ack_o) |=> !wb_ack_o);
  a_ack_pulse: assert property (wb_ack_o |=> !wb_ack_o);

  // ---------------- pad outputs ----------------
  // Doc (pin list): SCL/SDA outputs are always 0; open-drain through the enables.
  a_scl_o0: assert property (scl_pad_o == 1'b0);
  a_sda_o0: assert property (sda_pad_o == 1'b0);

  // ---------------- reset values ----------------
  // Doc (register descriptions): reset values after sync or async reset.
  a_rst_vals: assert property ((($past(wb_rst_i) || $past(arst_i)) && na) |->
      (prer == 16'hffff && ctr == 8'h00 && txr == 8'h00 && sladr == 7'b1111110 && cr == 8'h00
       && !al && !rxack && !tip && !irq_flag && !slave_mode && !wb_inta_o));

  // ---------------- register write and hold ----------------
  // Doc register map: PRERlo/PRERhi/CTR/TXR/SLADR are written by bus writes to their address.
  a_prerlo_wr: assert property ((na && wb_wacc && wb_adr_i == 3'd0) |=> (arst_i || prer[7:0]  == $past(wb_dat_i)));
  a_prerhi_wr: assert property ((na && wb_wacc && wb_adr_i == 3'd1) |=> (arst_i || prer[15:8] == $past(wb_dat_i)));
  a_ctr_wr:    assert property ((na && wb_wacc && wb_adr_i == 3'd2) |=> (arst_i || ctr == $past(wb_dat_i)));
  a_txr_wr:    assert property ((na && wb_wacc && wb_adr_i == 3'd3) |=> (arst_i || txr == $past(wb_dat_i)));
  a_sladr_wr:  assert property ((na && wb_wacc && wb_adr_i == 3'd7) |=> (arst_i || sladr == $past(wb_dat_i[6:0])));
  // Hold: with no write to the address the register keeps its value (reads never change it).
  a_prerlo_hold: assert property ((na && !(wb_wacc && wb_adr_i == 3'd0)) |=> (arst_i || $stable(prer[7:0])));
  a_prerhi_hold: assert property ((na && !(wb_wacc && wb_adr_i == 3'd1)) |=> (arst_i || $stable(prer[15:8])));
  a_ctr_hold:    assert property ((na && !(wb_wacc && wb_adr_i == 3'd2)) |=> (arst_i || $stable(ctr)));
  a_txr_hold:    assert property ((na && !(wb_wacc && wb_adr_i == 3'd3)) |=> (arst_i || $stable(txr)));
  a_sladr_hold:  assert property ((na && !(wb_wacc && wb_adr_i == 3'd7)) |=> (arst_i || $stable(sladr)));

  // ---------------- command register ----------------
  // Doc CR: writable only while the core is enabled (CTR[7]); the write loads all 8 bits.
  a_cr_wr: assert property ((na && cmd_wr) |=> (arst_i || cr == $past(wb_dat_i)));
  // A write access to another register, or to CR with the core disabled, leaves CR unchanged.
  a_cr_wacc_other: assert property ((na && wb_wacc && !cmd_wr) |=> (arst_i || $stable(cr)));
  // Without a write access: self-clearing bits 2,1,0 (reserved, SL_CONT, IACK) read 0 next cycle.
  a_cr_selfclr: assert property ((na && !wb_wacc) |=> (arst_i || cr[2:0] == 3'b000));
  // ACK bit (3) holds without a write.
  a_cr_ack_hold: assert property ((na && !wb_wacc) |=> (arst_i || cr[3] == $past(cr[3])));
  // Doc CR: STA/STO/RD/WR clear when the command completes or on arbitration loss.
  a_cr_cmd_clr: assert property ((na && !wb_wacc && (done || i2c_al)) |=> (arst_i || cr[7:4] == 4'h0));
  a_cr_cmd_hold: assert property ((na && !wb_wacc && !done && !i2c_al) |=> (arst_i || cr[7:4] == $past(cr[7:4])));

  // ---------------- read-back (end to end) ----------------
  // Doc register map: a write followed by a read of the same address returns the data.
  a_rb_prerlo: assert property ((na && !wb_rst_i && wb_wacc && wb_adr_i == 3'd0) ##1 (na && wb_adr_i == 3'd0) |=> wb_dat_o == $past(wb_dat_i,2));
  a_rb_prerhi: assert property ((na && !wb_rst_i && wb_wacc && wb_adr_i == 3'd1) ##1 (na && wb_adr_i == 3'd1) |=> wb_dat_o == $past(wb_dat_i,2));
  a_rb_ctr:    assert property ((na && !wb_rst_i && wb_wacc && wb_adr_i == 3'd2) ##1 (na && wb_adr_i == 3'd2) |=> wb_dat_o == $past(wb_dat_i,2));
  // TXR is written at address 3 but read back at address 5 (debug read).
  a_rb_txr:    assert property ((na && !wb_rst_i && wb_wacc && wb_adr_i == 3'd3) ##1 (na && wb_adr_i == 3'd5) |=> wb_dat_o == $past(wb_dat_i,2));
  a_rb_sladr:  assert property ((na && !wb_rst_i && wb_wacc && wb_adr_i == 3'd7) ##1 (na && wb_adr_i == 3'd7) |=> wb_dat_o == {1'b0, $past(wb_dat_i[6:0],2)});
  // Read data mux: what each address returns one cycle later.
  a_rd_prerlo: assert property (wb_adr_i == 3'd0 |=> wb_dat_o == $past(prer[7:0]));
  a_rd_prerhi: assert property (wb_adr_i == 3'd1 |=> wb_dat_o == $past(prer[15:8]));
  a_rd_ctr:    assert property (wb_adr_i == 3'd2 |=> wb_dat_o == $past(ctr));
  a_rd_rxr:    assert property (wb_adr_i == 3'd3 |=> wb_dat_o == $past(rxr));
  // Doc SR layout: RxACK, BUSY, AL, slave mode, SLAVE_DAT_AVAIL, SLAVE_DAT_REQ, TIP, IF.
  a_rd_sr:     assert property (wb_adr_i == 3'd4 |=> wb_dat_o == $past({rxack, i2c_busy, al, slave_mode, slave_dat_avail, slave_dat_req, tip, irq_flag}));
  a_rd_txr:    assert property (wb_adr_i == 3'd5 |=> wb_dat_o == $past(txr));
  a_rd_cr:     assert property (wb_adr_i == 3'd6 |=> wb_dat_o == $past(cr));
  a_rd_sladr:  assert property (wb_adr_i == 3'd7 |=> wb_dat_o == {1'b0, $past(sladr)});

  // ---------------- status register ----------------
  // Doc SR.TIP: transfer in progress while a read or write command is pending (one cycle later).
  a_tip_follow: assert property (na |=> (arst_i || tip == $past(rd || wr)));
  // Doc SR.RxACK: tracks the acknowledge received from the byte controller.
  a_rxack_follow: assert property (na |=> (arst_i || rxack == $past(irxack)));
  // Doc SR.AL: set on arbitration loss, stays until the next START command bit is written.
  a_al_set:  assert property ((na && i2c_al) |=> (arst_i || al));
  a_al_hold: assert property ((na && al && !sta && !i2c_al) |=> (arst_i || al));
  a_al_clr:  assert property ((na && al && sta && !i2c_al) |=> (arst_i || !al));
  a_al_rise: assert property ((na && !al && !i2c_al) |=> (arst_i || !al));
  // A command with arbitration loss is cancelled: no command bit survives without a write.
  // Doc SR.IF: set on end of transfer / arbitration loss / slave events; cleared by IACK; IACK wins.
  a_if_iack:  assert property ((na && iack) |=> (arst_i || !irq_flag));
  a_if_set:   assert property ((na && !iack && (done || slave_done || i2c_al || slave_dat_req || slave_dat_avail)) |=> (arst_i || irq_flag));
  a_if_hold:  assert property ((na && !iack && irq_flag) |=> (arst_i || irq_flag));
  a_if_quiet: assert property ((na && !iack && !irq_flag && !done && !slave_done && !i2c_al && !slave_dat_req && !slave_dat_avail) |=> (arst_i || !irq_flag));
  // Doc: interrupt only asserted when IEN (CTR[6]) is set; follows IF one cycle later.
  a_inta_on:  assert property ((na && irq_flag && ien) |=> (arst_i || wb_inta_o));
  a_inta_off: assert property ((na && !(irq_flag && ien)) |=> (arst_i || !wb_inta_o));
  // Slave-mode status bit updates on command done, else holds.
  a_slmode_upd:  assert property ((na && done) |=> (arst_i || slave_mode == $past(slave_act)));
  a_slmode_hold: assert property ((na && !done) |=> (arst_i || $stable(slave_mode)));
endmodule

bind i2c_master_top i2c_sva u_i2c_sva (.*);
