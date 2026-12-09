// SVA checker for the OpenCores I2C master (with slave-mode extension).
// Top module: i2c_master_top. Clock: wb_clk_i. Reset: wb_rst_i (active high).
module i2c_sva #(
  parameter       ARST_LVL           = 1'b1,
  parameter [6:0] DEFAULT_SLAVE_ADDR = 7'b111_1110
) (
  input        wb_clk_i,
  input        wb_rst_i,
  input        arst_i,
  input  [2:0] wb_adr_i,
  input  [7:0] wb_dat_i,
  input  [7:0] wb_dat_o,
  input        wb_we_i,
  input        wb_stb_i,
  input        wb_cyc_i,
  input        wb_ack_o,
  input        wb_inta_o,
  input        scl_pad_i,
  input        scl_padoen_o,
  input        sda_pad_i,
  input        sda_padoen_o,
  // top-level internals
  input [15:0] prer,
  input [7:0]  ctr,
  input [7:0]  txr,
  input [7:0]  rxr,
  input [7:0]  cr,
  input [7:0]  sr,
  input [6:0]  sladr,
  input        done,
  input        slave_done,
  input        slave_dat_req,
  input        slave_dat_avail,
  input        irxack,
  input        rxack,
  input        tip,
  input        irq_flag,
  input        i2c_busy,
  input        i2c_al,
  input        al,
  input        slave_mode,
  input        slave_act,
  input        sta, sto, rd, wr, ack, iack, sl_cont,
  // byte controller internals
  input [9:0]  byte_state,
  input [2:0]  dcnt,
  input [7:0]  byte_sr,
  input        ld,
  input        shift,
  input [3:0]  core_cmd,
  input        core_txd,
  input        core_ack,
  input        core_rxd,
  input        master_mode,
  input        sl_wait,
  input [1:0]  slave_cmd_out,
  input        slave_ack,
  // bit controller internals
  input [17:0] bit_state,
  input [15:0] cnt,
  input        clk_en,
  input        slave_wait,
  input [13:0] filter_cnt,
  input [1:0]  cSCL, cSDA,
  input [2:0]  fSCL, fSDA,
  input        sSCL, sSDA, dSCL, dSDA,
  input        sta_condition,
  input        sto_condition,
  input        cmd_stop,
  input        sda_chk,
  input        scl_oen_master,
  input        sda_oen_master,
  input        scl_oen_slave,
  input        sda_oen_slave,
  input [4:0]  slave_state,
  input [3:0]  slave_cnt,
  input [7:0]  slave_adr,
  input        slave_adr_received,
  input        bit_slave_act
);

  default clocking cb @(posedge wb_clk_i); endclocking
  default disable iff (wb_rst_i);

  // ---------------------------------------------------------------- constants
  localparam [3:0] CMD_NOP = 4'b0000, CMD_START = 4'b0001, CMD_STOP = 4'b0010,
                   CMD_WRITE = 4'b0100, CMD_READ = 4'b1000;
  localparam [1:0] SCMD_NOP = 2'b00, SCMD_WRITE = 2'b01, SCMD_READ = 2'b10;

  // byte controller states
  localparam [9:0] ST_IDLE = 10'h000, ST_START = 10'h001, ST_READ = 10'h002,
                   ST_WRITE = 10'h004, ST_ACK = 10'h008, ST_STOP = 10'h010,
                   ST_SL_ACK = 10'h020, ST_SL_RD = 10'h040, ST_SL_WR = 10'h080,
                   ST_SL_WAIT = 10'h100, ST_SL_PRELOAD = 10'h200;
  // bit controller states
  localparam [17:0] B_IDLE = 18'h0,
    B_START_A = 18'h1, B_START_B = 18'h2, B_START_C = 18'h4, B_START_D = 18'h8,
    B_START_E = 18'h10, B_STOP_A = 18'h20, B_STOP_B = 18'h40, B_STOP_C = 18'h80,
    B_STOP_D = 18'h100, B_RD_A = 18'h200, B_RD_B = 18'h400, B_RD_C = 18'h800,
    B_RD_D = 18'h1000, B_WR_A = 18'h2000, B_WR_B = 18'h4000, B_WR_C = 18'h8000,
    B_WR_D = 18'h10000;
  // bit controller slave states
  localparam [4:0] S_IDLE = 5'b00000, S_WR = 5'b00001, S_WR_A = 5'b00010,
                   S_RD = 5'b00100, S_RD_A = 5'b01000, S_W1 = 5'b10000,
                   S_W2 = 5'b10001;

  // ---------------------------------------------------------------- aux logic
  wire core_en  = ctr[7];
  wire ien      = ctr[6];
  wire slave_en = ctr[5];
  wire wb_write = wb_ack_o && wb_we_i;              // register write strobe
  wire wb_read  = wb_ack_o && !wb_we_i;             // read data valid
  wire cr_write = wb_write && (wb_adr_i == 3'd4);
  // byte controller synchronous clear: arbitration lost or START/STOP seen
  wire byte_clr = i2c_al || sta_condition || sto_condition;
  wire go       = (rd || wr || sto) && !done;
  wire sl_match = slave_en && slave_adr_received && (slave_adr[7:1] == sladr);
  wire idle_go  = (byte_state == ST_IDLE) && !byte_clr && !sl_match && go && !slave_act;
  wire scl_sync = dSCL && !sSCL && scl_padoen_o;
  wire master_st = byte_state inside {ST_START, ST_READ, ST_WRITE, ST_ACK, ST_STOP};
  wire slave_st  = byte_state inside {ST_SL_ACK, ST_SL_RD, ST_SL_WR, ST_SL_WAIT, ST_SL_PRELOAD};

  // Software-visible register model, updated only by Wishbone writes (doc 3.1)
  reg [15:0] m_prer;
  reg [7:0]  m_ctr, m_txr;
  reg [6:0]  m_sladr;
  always @(posedge wb_clk_i)
    if (wb_rst_i) begin
      m_prer <= 16'hffff; m_ctr <= 8'h00; m_txr <= 8'h00; m_sladr <= DEFAULT_SLAVE_ADDR;
    end else if (wb_write) begin
      case (wb_adr_i)
        3'd0: m_prer[7:0]  <= wb_dat_i;
        3'd1: m_prer[15:8] <= wb_dat_i;
        3'd2: m_ctr        <= wb_dat_i;
        3'd3: m_txr        <= wb_dat_i;
        3'd7: m_sladr      <= wb_dat_i[6:0];
        default: ;
      endcase
    end

  // ================================================================ environment
  // Doc 2.2: "Use either [arst_i] or [wb_rst_i], tie the other to a negated state."
  // The setup script uses wb_rst_i, so arst_i is tied to its negated level.
  m_arst_tied: assume property (arst_i != ARST_LVL);

  // ================================================================ reset values
  // Doc 3.2: PRER=0xFFFF, CTR=0x00, TXR=0x00, RXR=0x00, CR=0x00, SR=0x00.
  a_rst_regs: assert property ($past(wb_rst_i) |->
      prer == 16'hffff && ctr == 8'h00 && txr == 8'h00 && rxr == 8'h00 &&
      cr == 8'h00 && sr == 8'h00 && sladr == DEFAULT_SLAVE_ADDR);
  // RTL reset: no interrupt, both I2C lines released, FSMs idle, divider reloaded.
  a_rst_out: assert property ($past(wb_rst_i) |->
      !wb_inta_o && scl_padoen_o && sda_padoen_o);
  a_rst_fsm: assert property ($past(wb_rst_i) |->
      byte_state == ST_IDLE && bit_state == B_IDLE && slave_state == S_IDLE &&
      clk_en && !master_mode && !done && core_cmd == CMD_NOP);

  // ================================================================ Wishbone
  // Doc 2.2: each access takes 2 cycles -> ack one cycle after cyc&stb, never back to back.
  a_ack_resp:   assert property (wb_cyc_i && wb_stb_i && !wb_ack_o |=> wb_ack_o);
  a_ack_noreq:  assert property (!(wb_cyc_i && wb_stb_i) |=> !wb_ack_o);
  a_ack_single: assert property (wb_ack_o |=> !wb_ack_o);

  // Doc 3.1 register map: a read returns the register addressed in the request cycle.
  a_rd_prerlo: assert property (wb_read && !$past(wb_rst_i) && $past(wb_adr_i) == 3'd0 |-> wb_dat_o == $past(m_prer[7:0]));
  a_rd_prerhi: assert property (wb_read && !$past(wb_rst_i) && $past(wb_adr_i) == 3'd1 |-> wb_dat_o == $past(m_prer[15:8]));
  a_rd_ctr:    assert property (wb_read && !$past(wb_rst_i) && $past(wb_adr_i) == 3'd2 |-> wb_dat_o == $past(m_ctr));
  // Doc 3.2.4: RXR at 0x03 holds the last received byte (DataIO shift register).
  a_rd_rxr:    assert property (wb_read && !$past(wb_rst_i) && $past(wb_adr_i) == 3'd3 |-> wb_dat_o == $past(byte_sr));
  // Doc 3.2.6: SR at 0x04; bit 4 reads as zero (slave_mode is never set, see a_slave_mode_zero).
  a_rd_sr:     assert property (wb_read && !$past(wb_rst_i) && $past(wb_adr_i) == 3'd4 |-> wb_dat_o ==
                 $past({rxack, i2c_busy, al, 1'b0, slave_dat_avail, slave_dat_req, tip, irq_flag}));
  // RTL debug read ports: TXR at 5, CR at 6, slave address at 7 (bit 7 reads 0).
  a_rd_txr:    assert property (wb_read && !$past(wb_rst_i) && $past(wb_adr_i) == 3'd5 |-> wb_dat_o == $past(m_txr));
  a_rd_cr:     assert property (wb_read && !$past(wb_rst_i) && $past(wb_adr_i) == 3'd6 |-> wb_dat_o == $past(cr));
  a_rd_sladr:  assert property (wb_read && !$past(wb_rst_i) && $past(wb_adr_i) == 3'd7 |-> wb_dat_o == {1'b0, $past(m_sladr)});

  // Registers equal the software-written value (written only through Wishbone).
  a_prer_model:  assert property (prer == m_prer);
  a_ctr_model:   assert property (ctr == m_ctr);
  a_txr_model:   assert property (txr == m_txr);
  a_sladr_model: assert property (sladr == m_sladr);

  // Hold: a register changes only on a write to its own address.
  a_prerlo_hold: assert property (!(wb_write && wb_adr_i == 3'd0) |=> $stable(prer[7:0]));
  a_prerhi_hold: assert property (!(wb_write && wb_adr_i == 3'd1) |=> $stable(prer[15:8]));
  a_ctr_hold:    assert property (!(wb_write && wb_adr_i == 3'd2) |=> $stable(ctr));
  a_txr_hold:    assert property (!(wb_write && wb_adr_i == 3'd3) |=> $stable(txr));
  a_sladr_hold:  assert property (!(wb_write && wb_adr_i == 3'd7) |=> $stable(sladr));

  // ================================================================ Command register
  // Doc 3.2.2: the core responds to new commands only when EN is set.
  a_cr_write_en:   assert property (cr_write && core_en |=> cr == $past(wb_dat_i));
  a_cr_write_dis:  assert property (cr_write && !core_en |=> $stable(cr));
  // RTL: a write to any other address leaves CR (incl. auto-clear) untouched.
  a_cr_other_wr:   assert property (wb_write && wb_adr_i != 3'd4 |=> $stable(cr));
  // Doc 3.2.5: IACK and the reserved bits are cleared automatically -> single-cycle pulses
  // (a CR write cannot occur in the cycle after a write since ack is never back to back).
  a_iack_pulse:    assert property (cr[0] |=> !cr[0]);
  a_slcont_pulse:  assert property (cr[1] |=> !cr[1]);
  a_cr2_pulse:     assert property (cr[2] |=> !cr[2]);
  // Doc 3.2.5: STA/STO/RD/WR cleared when the command completes or arbitration is lost.
  a_cmd_clr_done:  assert property ((done || i2c_al) && !wb_write |=> cr[7:4] == 4'h0);
  a_cmd_hold:      assert property (!done && !i2c_al && !wb_write |=> $stable(cr[7:3]));
  a_ackbit_hold:   assert property (!wb_write |=> $stable(cr[3]));

  // ================================================================ Status / interrupt
  // Doc 3.2.6 / 4.2.3: TIP is set while a read/write command is pending.
  a_tip_set:   assert property (cr_write && core_en && (wb_dat_i[5] || wb_dat_i[4]) |=> ##1 tip);
  a_tip_noset: assert property (cr_write && core_en && !(wb_dat_i[5] || wb_dat_i[4]) |=> ##1 !tip);
  a_tip_hold:  assert property ((rd || wr) && !done && !i2c_al && !wb_write |=> tip ##1 tip);
  // Doc 4.2.3: when the transfer is done TIP is reset and IF is set.
  a_done_tip:  assert property (done && !wb_write |=> ##1 !tip);
  a_done_if:   assert property (done && !iack |=> irq_flag);
  // Doc 3.2.6: IF is set on arbitration lost.
  a_al_if:     assert property (i2c_al && !iack |=> irq_flag);
  // RTL: slave events also raise IF; pending slave requests keep re-raising it.
  a_slv_if:    assert property ((slave_done || slave_dat_req || slave_dat_avail) && !iack |=> irq_flag);
  // Doc 3.2.5: IACK clears a pending interrupt (has priority over new set events).
  a_iack_clr:  assert property (iack |=> !irq_flag);
  a_iack_e2e:  assert property (cr_write && core_en && wb_dat_i[0] |=> ##1 !irq_flag);
  a_if_hold:   assert property (irq_flag && !iack |=> irq_flag);
  a_if_noset:  assert property (!irq_flag && !(done || slave_done || i2c_al || slave_dat_req || slave_dat_avail) |=> !irq_flag);
  // Doc 3.2.2 / 3.2.6: interrupt request only when IF and IEN.
  a_inta_set:  assert property (irq_flag && ien |=> wb_inta_o);
  a_inta_clr:  assert property (!(irq_flag && ien) |=> !wb_inta_o);
  // Doc 3.2.6: AL is set when arbitration is lost; RTL clears it on a new STA command.
  a_al_set:    assert property (i2c_al |=> al);
  a_al_hold:   assert property (al && !sta |=> al);
  a_al_clr:    assert property (al && sta && !i2c_al |=> !al);
  a_al_only:   assert property (!al && !i2c_al |=> !al);
  // Doc 3.2.6: Busy '1' after START detected, '0' after STOP detected.
  a_busy_set:  assert property (sta_condition |=> i2c_busy);
  a_busy_clr:  assert property (sto_condition |=> !i2c_busy);
  a_busy_hold: assert property (!sta_condition && !sto_condition |=> $stable(i2c_busy));
  // Doc 3.2.6: RxACK reflects the acknowledge received (registered copy of ack_out).
  a_rxack_path: assert property (##1 rxack == $past(irxack));
  // SR[4] (reserved): slave_mode is loaded from slave_act only on done, which only
  // occurs in master states where slave_act is 0 -> always reads 0 as documented.
  a_done_noslave:    assert property (done |-> !slave_act);
  a_slave_mode_zero: assert property (!slave_mode);

  // ================================================================ Clock generator
  // Doc 5.1: clk_en pulses when the prescale counter reloads with PRER.
  a_clken_reload: assert property (clk_en && !$past(wb_rst_i) |-> cnt == $past(prer));
  a_cnt_zero:     assert property (cnt == 16'h0 |=> clk_en);
  a_cnt_dis:      assert property (!core_en |=> clk_en);
  a_cnt_sync:     assert property (scl_sync |=> clk_en);
  a_cnt_dec:      assert property (core_en && cnt != 16'h0 && !scl_sync && !slave_wait |=>
                                   cnt == $past(cnt) - 16'h1 && !clk_en);
  // Doc 4.3.2: clock stretching freezes the divider.
  a_cnt_stretch:  assert property (core_en && cnt != 16'h0 && !scl_sync && slave_wait |=>
                                   $stable(cnt) && !clk_en);
  // Doc 4.3.2: wait state starts when the core releases SCL but SCL stays low,
  // and lasts until SCL is seen high.
  a_sw_set:  assert property ($rose(scl_padoen_o) && !sSCL |=> slave_wait);
  a_sw_hold: assert property (slave_wait && !sSCL |=> slave_wait);
  a_sw_end:  assert property (sSCL |=> !slave_wait);
  a_sw_only: assert property (!slave_wait && !($rose(scl_padoen_o) && !sSCL) |=> !slave_wait);

  // ================================================================ Input filtering
  // 2-FF synchronizer for SCL/SDA inputs.
  a_sync_scl: assert property (!$past(wb_rst_i) && !$past(wb_rst_i, 2) |-> cSCL[1] == $past(scl_pad_i, 2));
  a_sync_sda: assert property (!$past(wb_rst_i) && !$past(wb_rst_i, 2) |-> cSDA[1] == $past(sda_pad_i, 2));
  // Filter tick counter: reload with PRER/4, count down, cleared while disabled.
  a_fcnt_dis:    assert property (!core_en |=> filter_cnt == 14'h0);
  a_fcnt_reload: assert property (core_en && filter_cnt == 14'h0 |=> filter_cnt == $past(prer[15:2]));
  a_fcnt_dec:    assert property (core_en && filter_cnt != 14'h0 |=> filter_cnt == $past(filter_cnt) - 14'd1);
  // Filter taps only advance on a filter tick, sampling the synchronized line.
  a_filt_hold:   assert property (filter_cnt != 14'h0 |=> $stable(fSCL) && $stable(fSDA));
  a_filt_samp:   assert property (filter_cnt == 14'h0 |=> fSCL[0] == $past(cSCL[1]) && fSDA[0] == $past(cSDA[1]));
  // Majority filter: unanimous taps decide the filtered level.
  a_maj_scl1: assert property (fSCL == 3'b111 |=> sSCL);
  a_maj_scl0: assert property (fSCL == 3'b000 |=> !sSCL);
  a_maj_sda1: assert property (fSDA == 3'b111 |=> sSDA);
  a_maj_sda0: assert property (fSDA == 3'b000 |=> !sSDA);
  // Doc 4.2.1/4.2.4: START = SDA falls while SCL high, STOP = SDA rises while SCL high.
  a_sta_det:  assert property (sSCL && $fell(sSDA) && !$past(wb_rst_i) |=> sta_condition);
  a_sto_det:  assert property (sSCL && $rose(sSDA) && !$past(wb_rst_i) |=> sto_condition);
  a_sta_only: assert property (sta_condition |-> $past(sSCL) && !$past(sSDA) && $past(dSDA));
  a_sto_only: assert property (sto_condition |-> $past(sSCL) && $past(sSDA) && !$past(dSDA));
  a_sta_sto_excl: assert property (!(sta_condition && sto_condition));
  // Doc 4.1: each bit is sampled on the rising edge of SCL; held otherwise.
  a_rxd_samp: assert property ($rose(sSCL) && !$past(wb_rst_i) |=> core_rxd == $past(sSDA));
  a_rxd_hold: assert property (!$rose(sSCL) && !$past(wb_rst_i) |=> $stable(core_rxd));

  // ================================================================ Bit controller FSM
  a_bit_onehot:  assert property ($onehot0(bit_state));
  // FSM and line drivers only move on a clock-enable tick.
  a_bit_hold:    assert property (!clk_en && !i2c_al |=> $stable(bit_state) &&
                     $stable(scl_oen_master) && $stable(sda_oen_master) && $stable(sda_chk));
  // Idle keeps the bus lines where they are.
  a_bit_idle_lines: assert property (bit_state == B_IDLE && !i2c_al |=>
                     $stable(scl_oen_master) && $stable(sda_oen_master));
  // Doc 5.3: command dispatch from idle.
  a_bit_dispatch: assert property (bit_state == B_IDLE && clk_en && !i2c_al |=>
      bit_state == ($past(core_cmd) == CMD_START ? B_START_A :
                    $past(core_cmd) == CMD_STOP  ? B_STOP_A  :
                    $past(core_cmd) == CMD_WRITE ? B_WR_A    :
                    $past(core_cmd) == CMD_READ  ? B_RD_A    : B_IDLE));
  // Doc 5.3: each command proceeds through its phases A,B,C,D(,E) then idle.
  property p_next(s, n); bit_state == s && clk_en && !i2c_al |=> bit_state == n; endproperty
  a_nx_sta_a: assert property (p_next(B_START_A, B_START_B));
  a_nx_sta_b: assert property (p_next(B_START_B, B_START_C));
  a_nx_sta_c: assert property (p_next(B_START_C, B_START_D));
  a_nx_sta_d: assert property (p_next(B_START_D, B_START_E));
  a_nx_sta_e: assert property (p_next(B_START_E, B_IDLE));
  a_nx_sto_a: assert property (p_next(B_STOP_A, B_STOP_B));
  a_nx_sto_b: assert property (p_next(B_STOP_B, B_STOP_C));
  a_nx_sto_c: assert property (p_next(B_STOP_C, B_STOP_D));
  a_nx_sto_d: assert property (p_next(B_STOP_D, B_IDLE));
  a_nx_rd_a:  assert property (p_next(B_RD_A, B_RD_B));
  a_nx_rd_b:  assert property (p_next(B_RD_B, B_RD_C));
  a_nx_rd_c:  assert property (p_next(B_RD_C, B_RD_D));
  a_nx_rd_d:  assert property (p_next(B_RD_D, B_IDLE));
  a_nx_wr_a:  assert property (p_next(B_WR_A, B_WR_B));
  a_nx_wr_b:  assert property (p_next(B_WR_B, B_WR_C));
  a_nx_wr_c:  assert property (p_next(B_WR_C, B_WR_D));
  a_nx_wr_d:  assert property (p_next(B_WR_D, B_IDLE));
  // Bit command acknowledge: one cycle, only after a final phase.
  a_bit_ack_set: assert property (clk_en && !i2c_al &&
      bit_state inside {B_START_E, B_STOP_D, B_RD_D, B_WR_D} |=> core_ack);
  a_bit_ack_only: assert property (core_ack |-> bit_state == B_IDLE &&
      $past(bit_state inside {B_START_E, B_STOP_D, B_RD_D, B_WR_D}));
  a_bit_ack_pulse: assert property (core_ack |=> !core_ack);

  // Doc 5.3 waveforms: SCL/SDA levels (1 = released/high) during each phase.
  a_lv_sta_b: assert property (bit_state == B_START_B |-> sda_oen_master);
  a_lv_sta_c: assert property (bit_state == B_START_C |-> scl_oen_master && sda_oen_master);
  a_lv_sta_de: assert property (bit_state inside {B_START_D, B_START_E} |-> scl_oen_master && !sda_oen_master);
  a_lv_sto_b: assert property (bit_state == B_STOP_B |-> !scl_oen_master && !sda_oen_master);
  a_lv_sto_cd: assert property (bit_state inside {B_STOP_C, B_STOP_D} |-> scl_oen_master && !sda_oen_master);
  a_lv_rd_b:  assert property (bit_state == B_RD_B |-> !scl_oen_master && sda_oen_master);
  a_lv_rd_cd: assert property (bit_state inside {B_RD_C, B_RD_D} |-> scl_oen_master && sda_oen_master);
  a_lv_wr_b:  assert property (bit_state == B_WR_B |-> !scl_oen_master);
  a_lv_wr_cd: assert property (bit_state inside {B_WR_C, B_WR_D} |-> scl_oen_master);
  // Levels left behind after each command completes.
  a_lv_after_sta: assert property (core_ack && $past(bit_state == B_START_E) |-> !scl_oen_master && !sda_oen_master);
  a_lv_after_sto: assert property (core_ack && $past(bit_state == B_STOP_D)  |-> scl_oen_master && sda_oen_master);
  a_lv_after_rd:  assert property (core_ack && $past(bit_state == B_RD_D)    |-> !scl_oen_master && sda_oen_master);
  a_lv_after_wr:  assert property (core_ack && $past(bit_state == B_WR_D)    |-> !scl_oen_master);
  // On the pins (master mode): START and STOP conditions are visible.
  a_pin_start: assert property (master_mode && bit_state inside {B_START_D, B_START_E} |-> scl_padoen_o && !sda_padoen_o);
  a_pin_stop:  assert property (master_mode && bit_state inside {B_STOP_C, B_STOP_D} |-> scl_padoen_o && !sda_padoen_o);
  a_pin_sclhi: assert property (master_mode && bit_state inside {B_RD_C, B_RD_D, B_WR_C, B_WR_D} |-> scl_padoen_o);

  // SDA is checked (arbitration) exactly in the last write phase.
  a_sdachk: assert property (sda_chk == (bit_state == B_WR_D));
  // Doc 3.2.6: arbitration lost when driving SDA high but SDA is low,
  // or a STOP is detected that was not requested.
  a_al_sda:  assert property (sda_chk && !sSDA && sda_padoen_o |=> i2c_al);
  a_al_stop: assert property (bit_state != B_IDLE && sto_condition && !cmd_stop |=> i2c_al);
  a_al_why:  assert property (i2c_al |-> $past((sda_chk && !sSDA && sda_padoen_o) ||
                                                (bit_state != B_IDLE && sto_condition && !cmd_stop)));
  // Doc features: arbitration lost cancels the transfer and releases the bus.
  a_al_cancel_bit:  assert property (i2c_al |=> bit_state == B_IDLE && scl_oen_master &&
                                     sda_oen_master && !sda_chk && !core_ack);
  a_al_cancel_cmd:  assert property (i2c_al && !wb_write |=> cr[7:4] == 4'h0);

  // ================================================================ Byte controller FSM
  a_byte_onehot: assert property ($onehot0(byte_state));
  a_core_cmd_legal: assert property (core_cmd inside {CMD_NOP, CMD_START, CMD_STOP, CMD_WRITE, CMD_READ});
  // core_cmd tracks the byte state.
  a_cmd_idle:  assert property ((byte_state == ST_IDLE || slave_st) |-> core_cmd == CMD_NOP);
  a_cmd_start: assert property (byte_state == ST_START |-> core_cmd == CMD_START);
  a_cmd_stop:  assert property (byte_state == ST_STOP  |-> core_cmd == CMD_STOP);
  a_cmd_write: assert property (byte_state == ST_WRITE |-> core_cmd == CMD_WRITE);
  a_cmd_read:  assert property (byte_state == ST_READ  |-> core_cmd == CMD_READ);
  a_cmd_ack:   assert property (byte_state == ST_ACK   |-> core_cmd inside {CMD_READ, CMD_WRITE});
  // Arbitration lost / START / STOP on the bus reset the byte controller.
  a_byte_clr: assert property (byte_clr |=> byte_state == ST_IDLE && core_cmd == CMD_NOP &&
      !done && !ld && !shift && !slave_act && !master_mode && !slave_dat_req &&
      !slave_dat_avail && !sl_wait && !irxack && !slave_done && slave_cmd_out == SCMD_NOP);

  // Doc 5.2 flowchart, idle state.
  a_idle_stay: assert property (byte_state == ST_IDLE && !byte_clr && !sl_match && !go |=> byte_state == ST_IDLE);
  a_sta_alone: assert property (byte_state == ST_IDLE && !byte_clr && !sl_match && !(rd || wr || sto) |=> byte_state == ST_IDLE);
  a_idle_sta:  assert property (idle_go && sta |=> byte_state == ST_START && master_mode && ld);
  a_idle_rd:   assert property (idle_go && !sta && rd |=> byte_state == ST_READ && ld);
  a_idle_wr:   assert property (idle_go && !sta && !rd && wr |=> byte_state == ST_WRITE && ld);
  a_idle_sto:  assert property (idle_go && !sta && !rd && !wr |=> byte_state == ST_STOP && ld);
  // RTL: slave address match has priority over a pending master command.
  a_idle_slv:  assert property (byte_state == ST_IDLE && !byte_clr && sl_match |=>
                                byte_state == ST_SL_ACK && slave_act && !master_mode);
  // Master states wait for the bit controller.
  a_mst_wait:  assert property (master_st && !core_ack && !byte_clr |=> $stable(byte_state) && !done);
  // START generated -> READ if RD else WRITE.
  a_start_nx:  assert property (byte_state == ST_START && core_ack && !byte_clr |=>
                                byte_state == ($past(rd) ? ST_READ : ST_WRITE) && ld);
  // WRITE: 8 bits then ACK (read the slave's ack).
  a_wr_bit:    assert property (byte_state == ST_WRITE && core_ack && dcnt != 3'd0 && !byte_clr |=>
                                byte_state == ST_WRITE && shift);
  a_wr_last:   assert property (byte_state == ST_WRITE && core_ack && dcnt == 3'd0 && !byte_clr |=>
                                byte_state == ST_ACK && core_cmd == CMD_READ && !shift);
  // Doc 4.1: data transmitted MSB first from the shift register.
  a_wr_msb:    assert property (byte_state == ST_WRITE && !byte_clr |=> core_txd == $past(byte_sr[7]));
  // READ: shift each bit in; after the 8th drive the ACK bit from CR.ACK.
  a_rd_bit:    assert property (byte_state == ST_READ && core_ack && dcnt != 3'd0 && !byte_clr |=>
                                byte_state == ST_READ && shift);
  a_rd_last:   assert property (byte_state == ST_READ && core_ack && dcnt == 3'd0 && !byte_clr |=>
                                byte_state == ST_ACK && core_cmd == CMD_WRITE && shift && core_txd == $past(ack));
  // Doc 3.2.5: ACK bit (0=ACK, 1=NACK) is what the core sends as receiver.
  a_ack_txd:   assert property (byte_state == ST_ACK && !core_ack && !byte_clr |=> core_txd == $past(ack));
  // ACK phase done: STOP if requested, otherwise command done; RxACK captured.
  a_ack_stop:  assert property (byte_state == ST_ACK && core_ack && sto && !byte_clr |=>
                                byte_state == ST_STOP && core_cmd == CMD_STOP && !done && irxack == $past(core_rxd));
  a_ack_done:  assert property (byte_state == ST_ACK && core_ack && !sto && !byte_clr |=>
                                byte_state == ST_IDLE && done && irxack == $past(core_rxd));
  a_stop_done: assert property (byte_state == ST_STOP && core_ack && !byte_clr |=> byte_state == ST_IDLE && done);
  // done: one-cycle pulse, only on completion of ACK/STOP.
  a_done_pulse: assert property (done |=> !done);
  a_done_src:   assert property (done |-> byte_state == ST_IDLE && $past(core_ack) &&
                                 $past(byte_state inside {ST_ACK, ST_STOP}));
  // ack_out (RxACK source) only changes at an ACK phase or on a clear.
  a_ackout_hold: assert property (!byte_clr && !(byte_state == ST_ACK && core_ack) &&
                                  !(byte_state == ST_SL_ACK && slave_ack) |=> $stable(irxack));

  // Mode invariants.
  a_slvst_act:  assert property (slave_st |-> slave_act);
  a_mstst_act:  assert property (master_st |-> !slave_act);
  a_act_mm:     assert property (slave_act |-> !master_mode);
  a_mm_rise:    assert property ($rose(master_mode) |-> byte_state == ST_START);
  a_dat_wait:   assert property ((slave_dat_req || slave_dat_avail) == (byte_state == ST_SL_WAIT));
  a_dat_excl:   assert property (!(slave_dat_req && slave_dat_avail));
  a_slwait_st:  assert property (sl_wait |-> byte_state == ST_SL_WAIT);
  a_slwait_on:  assert property (byte_state == ST_SL_WAIT && $past(byte_state == ST_SL_WAIT) |-> sl_wait);

  // Slave-mode byte FSM.
  a_slack_wait:  assert property (byte_state == ST_SL_ACK && !slave_ack && !byte_clr |=>
                                  byte_state == ST_SL_ACK && core_txd == 1'b0);
  a_slack_ok:    assert property (byte_state == ST_SL_ACK && slave_ack && !core_rxd && !byte_clr |=>
      byte_state == ST_SL_WAIT && slave_done && !irxack &&
      slave_dat_req == $past(slave_adr[0]) && slave_dat_avail == !$past(slave_adr[0]));
  a_slack_nack:  assert property (byte_state == ST_SL_ACK && slave_ack && core_rxd && !byte_clr |=>
                                  byte_state == ST_IDLE && slave_done && irxack);
  a_slwait_hold: assert property (byte_state == ST_SL_WAIT && !sl_cont && !byte_clr |=>
      byte_state == ST_SL_WAIT && sl_wait && $stable(slave_dat_req) && $stable(slave_dat_avail));
  a_slwait_cont: assert property (byte_state == ST_SL_WAIT && sl_cont && !byte_clr |=>
      byte_state == ST_SL_PRELOAD && ld && !sl_wait && !slave_dat_req && !slave_dat_avail);
  a_preload:     assert property (byte_state == ST_SL_PRELOAD && !byte_clr |=>
      byte_state == ($past(slave_adr[0]) ? ST_SL_RD : ST_SL_WR));
  a_slrd_wait:   assert property (byte_state == ST_SL_RD && !slave_ack && !byte_clr |=> byte_state == ST_SL_RD);
  a_slrd_bit:    assert property (byte_state == ST_SL_RD && slave_ack && dcnt != 3'd0 && !byte_clr |=> byte_state == ST_SL_RD && shift);
  a_slrd_last:   assert property (byte_state == ST_SL_RD && slave_ack && dcnt == 3'd0 && !byte_clr |=> byte_state == ST_SL_ACK);
  a_slrd_msb:    assert property (byte_state == ST_SL_RD && !byte_clr |=> core_txd == $past(byte_sr[7]));
  a_slwr_wait:   assert property (byte_state == ST_SL_WR && !slave_ack && !byte_clr |=> byte_state == ST_SL_WR);
  a_slwr_bit:    assert property (byte_state == ST_SL_WR && slave_ack && dcnt != 3'd0 && !byte_clr |=> byte_state == ST_SL_WR && shift);
  a_slwr_last:   assert property (byte_state == ST_SL_WR && slave_ack && dcnt == 3'd0 && !byte_clr |=>
                                  byte_state == ST_SL_ACK && shift && core_txd == 1'b0);
  a_sldone_src:  assert property (slave_done |-> $past(byte_state == ST_SL_ACK && slave_ack));
  a_sldone_pulse: assert property (slave_done |=> !slave_done);

  // ================================================================ DataIO shift register
  // Doc 5.4: TXR copied into the shift register when a byte starts.
  a_sr_load:   assert property (ld |=> byte_sr == $past(txr) && dcnt == 3'd7);
  a_ld_sh_excl: assert property (!(ld && shift));
  // Doc 5.4: data shifted in from SDA, MSB first; bit counter decrements per bit.
  a_sr_shift:  assert property (shift |=> byte_sr == {$past(byte_sr[6:0]), $past(core_rxd)} &&
                                         dcnt == $past(dcnt) - 3'd1);
  a_dcnt_hold: assert property (!ld && !shift |=> $stable(dcnt));

  // ================================================================ Bit-level slave logic
  a_sst_legal:  assert property (slave_state inside {S_IDLE, S_WR, S_WR_A, S_RD, S_RD_A, S_W1, S_W2});
  // START detection restarts address reception.
  a_adr_start:  assert property (sta_condition |=> slave_cnt == 4'h8 && slave_adr == 8'h00 &&
                                 !slave_adr_received && bit_slave_act);
  a_adr_stop:   assert property (sto_condition |=> !slave_adr_received && !bit_slave_act);
  // Address bits shifted in MSB first on SCL rising edges.
  a_adr_shift:  assert property ($rose(sSCL) && !$past(wb_rst_i) && slave_cnt != 4'h0 && bit_slave_act &&
                                 !sta_condition |=> slave_adr == {$past(slave_adr[6:0]), $past(sSDA)} &&
                                 slave_cnt == $past(slave_cnt) - 4'd1);
  a_adr_idle:   assert property (!bit_slave_act && !sta_condition |=> $stable(slave_adr) && $stable(slave_cnt));
  a_adr_rcvd_src:   assert property (slave_adr_received && !$past(wb_rst_i) |-> $past(slave_cnt == 4'h0 && bit_slave_act));
  a_adr_rcvd_pulse: assert property (slave_adr_received |=> !slave_adr_received);
  // Slave bit FSM is reset by START or disabling the core: lines released.
  a_sbit_clr:   assert property (sta_condition || !core_en |=> slave_state == S_IDLE &&
                                 scl_oen_slave && sda_oen_slave && !slave_ack);
  // Slave only stretches SCL when the byte controller requests a wait state.
  a_sscl_wait:  assert property (!scl_oen_slave |-> $past(sl_wait));
  a_sscl_set:   assert property (sl_wait && core_en && !sta_condition |=> !scl_oen_slave);
  a_pin_slv_scl: assert property (!master_mode && !scl_padoen_o |-> $past(sl_wait));
  // Slave bit FSM sequencing.
  a_sb_idle_wr: assert property (slave_state == S_IDLE && core_en && !sta_condition && slave_cmd_out == SCMD_WRITE |=> slave_state == S_WR);
  a_sb_idle_rd: assert property (slave_state == S_IDLE && core_en && !sta_condition && slave_cmd_out == SCMD_READ |=> slave_state == S_RD && sda_oen_slave);
  a_sb_idle_nop: assert property (slave_state == S_IDLE && core_en && !sta_condition &&
                                  !(slave_cmd_out inside {SCMD_WRITE, SCMD_READ}) |=> slave_state == S_IDLE && sda_oen_slave);
  a_sb_wr_drive: assert property (slave_state == S_WR && !sSCL && !$past(sSCL) && !$past(wb_rst_i) && core_en && !sta_condition |=>
                                  slave_state == S_WR_A && sda_oen_slave == $past(core_txd));
  a_sb_wra_fall: assert property (slave_state == S_WR_A && $fell(sSCL) && !$past(wb_rst_i) && core_en && !sta_condition |=>
                                  slave_ack && slave_state == S_W1);
  a_sb_rd_rise:  assert property (slave_state == S_RD && $rose(sSCL) && !$past(wb_rst_i) && core_en && !sta_condition |=>
                                  slave_state == S_RD_A);
  a_sb_rda_fall: assert property (slave_state == S_RD_A && $fell(sSCL) && !$past(wb_rst_i) && core_en && !sta_condition |=>
                                  slave_ack && slave_state == S_W1);
  a_sb_w1: assert property (slave_state == S_W1 && core_en && !sta_condition |=> slave_state == S_W2);
  a_sb_w2: assert property (slave_state == S_W2 && core_en && !sta_condition |=> slave_state == S_IDLE);
  a_sack_state: assert property (slave_ack |-> slave_state == S_W1);
  a_sack_pulse: assert property (slave_ack |=> !slave_ack);
  // SDA driven by the slave stays put while waiting for SCL edges.
  a_ssda_hold:  assert property (slave_state inside {S_WR_A, S_RD, S_RD_A, S_W1, S_W2} && core_en &&
                                 !sta_condition |=> $stable(sda_oen_slave));

endmodule

bind i2c_master_top i2c_sva #(
  .ARST_LVL(ARST_LVL),
  .DEFAULT_SLAVE_ADDR(DEFAULT_SLAVE_ADDR)
) u_i2c_sva (
  .*,
  .byte_state      (byte_controller.c_state),
  .dcnt            (byte_controller.dcnt),
  .byte_sr         (byte_controller.sr),
  .ld              (byte_controller.ld),
  .shift           (byte_controller.shift),
  .core_cmd        (byte_controller.core_cmd),
  .core_txd        (byte_controller.core_txd),
  .core_ack        (byte_controller.core_ack),
  .core_rxd        (byte_controller.core_rxd),
  .master_mode     (byte_controller.master_mode),
  .sl_wait         (byte_controller.sl_wait),
  .slave_cmd_out   (byte_controller.slave_cmd_out),
  .slave_ack       (byte_controller.slave_ack),
  .bit_state       (byte_controller.bit_controller.c_state),
  .cnt             (byte_controller.bit_controller.cnt),
  .clk_en          (byte_controller.bit_controller.clk_en),
  .slave_wait      (byte_controller.bit_controller.slave_wait),
  .filter_cnt      (byte_controller.bit_controller.filter_cnt),
  .cSCL            (byte_controller.bit_controller.cSCL),
  .cSDA            (byte_controller.bit_controller.cSDA),
  .fSCL            (byte_controller.bit_controller.fSCL),
  .fSDA            (byte_controller.bit_controller.fSDA),
  .sSCL            (byte_controller.bit_controller.sSCL),
  .sSDA            (byte_controller.bit_controller.sSDA),
  .dSCL            (byte_controller.bit_controller.dSCL),
  .dSDA            (byte_controller.bit_controller.dSDA),
  .sta_condition   (byte_controller.bit_controller.sta_condition),
  .sto_condition   (byte_controller.bit_controller.sto_condition),
  .cmd_stop        (byte_controller.bit_controller.cmd_stop),
  .sda_chk         (byte_controller.bit_controller.sda_chk),
  .scl_oen_master  (byte_controller.bit_controller.scl_oen_master),
  .sda_oen_master  (byte_controller.bit_controller.sda_oen_master),
  .scl_oen_slave   (byte_controller.bit_controller.scl_oen_slave),
  .sda_oen_slave   (byte_controller.bit_controller.sda_oen_slave),
  .slave_state     (byte_controller.bit_controller.slave_state),
  .slave_cnt       (byte_controller.bit_controller.slave_cnt),
  .slave_adr       (byte_controller.bit_controller.slave_adr),
  .slave_adr_received (byte_controller.bit_controller.slave_adr_received),
  .bit_slave_act   (byte_controller.bit_controller.slave_act)
);
