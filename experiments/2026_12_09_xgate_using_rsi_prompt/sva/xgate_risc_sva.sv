// -----------------------------------------------------------------------------
// xgate_risc_sva : RISC core checker (risc_clk)
//
// Reset: async_rst_b = arst_i ^ ARST_LVL (spec 8); assertions are disabled
// while it is low.  Host-side strobes (write_xg*, perif_data, xge, xgdbg_*,
// clear_xgif_*) are sampled at risc_clk exactly as the RTL samples them.
// -----------------------------------------------------------------------------
module xgate_risc_sva #(parameter MAX_CHANNEL = 127) (
  input logic         risc_clk,
  input logic         async_rst_b,
  // internal state
  input logic [3:0]   cpu_state,
  input logic [15:0]  program_counter,
  input logic [15:0]  op_code,
  input logic [15:0]  load_data,
  input logic         software_error,
  input logic         cmd_dbg,
  input logic         cmd_change_pc,
  input logic [1:0]   chid_sm,
  input logic [15:0]  rd_data,
  input logic         op_code_error,
  input logic         semaph_stat,
  // outputs
  input logic [6:0]   xgchid,
  input logic [15:0]  xgr1,
  input logic [15:0]  xgr2,
  input logic [15:0]  xgr3,
  input logic [15:0]  xgr4,
  input logic [15:0]  xgr5,
  input logic [15:0]  xgr6,
  input logic [15:0]  xgr7,
  input logic         zero_flag,
  input logic         negative_flag,
  input logic         carry_flag,
  input logic         overflow_flag,
  input logic [127:1] xgif_status,
  input logic         xg_sw_irq,
  input logic         debug_active,
  input logic         debug_ack,
  input logic         single_step,
  input logic [15:0]  xgate_address,
  input logic         mem_access,
  input logic         write_mem_strb_l,
  input logic         write_mem_strb_h,
  // inputs
  input logic         xge,
  input logic         xgie,
  input logic         brk_irq_ena,
  input logic         xgsweif_c,
  input logic         xgss,
  input logic         xgdbg_clear,
  input logic [6:0]   int_req,
  input logic         mem_req_ack,
  input logic         ss_mem_ack,
  input logic [15:0]  read_mem_data,
  input logic [15:0]  perif_data,
  input logic [15:1]  xgvbr,
  input logic         write_xgchid,
  input logic         write_xgccr,
  input logic [1:0]   write_xgpc,
  input logic [1:0]   write_xgr1,
  input logic [1:0]   write_xgr2,
  input logic [1:0]   write_xgr3,
  input logic [1:0]   write_xgr4,
  input logic [1:0]   write_xgr5,
  input logic [1:0]   write_xgr6,
  input logic [1:0]   write_xgr7,
  input logic         clear_xgif_7,
  input logic         clear_xgif_6,
  input logic         clear_xgif_5,
  input logic         clear_xgif_4,
  input logic         clear_xgif_3,
  input logic         clear_xgif_2,
  input logic         clear_xgif_1,
  input logic         clear_xgif_0,
  input logic [15:0]  clear_xgif_data
);

  default clocking @(posedge risc_clk); endclocking
  default disable iff (!async_rst_b);

  // State encodings (xgate_risc localparams)
  localparam [3:0] IDLE = 4'b0000, CONT = 4'b0001, S_STALL = 4'b0010,
                   W_LOAD = 4'b0011, B_LOAD = 4'b0100, BREAK = 4'b0101,
                   BREAK_2 = 4'b0110, LD_INST = 4'b0111, DEBUG = 4'b1000,
                   BOOT_1 = 4'b1001, BOOT_2 = 4'b1010, BOOT_3 = 4'b1011,
                   CHG_CHID = 4'b1100;
  localparam [1:0] CHID_IDLE = 2'b00, CHID_TEST = 2'b10, CHID_WAIT = 2'b11;

  // Op codes
  localparam [15:0] OP_BRK = 16'h0000, OP_NOP = 16'h0100,
                    OP_RTS = 16'h0200, OP_SIF = 16'h0300;

  // ---------------------------------------------------------------------------
  // Auxiliary signals
  // ---------------------------------------------------------------------------
  // spec 4.6 / 5.2: host writes to XGPC/XGCCR/XGRn are accepted only when the
  // core is debug-active, or idle with the module disabled.
  wire host_ok = debug_active || (cpu_state == IDLE && !xge);
  // A thread may start: module enabled, a request pending, not in debug.
  wire start_req = xge && (int_req != 7'd0) && !debug_active;
  wire [3:0] flags = {negative_flag, zero_flag, overflow_flag, carry_flag};
  wire [7:0] clr = {clear_xgif_7, clear_xgif_6, clear_xgif_5, clear_xgif_4,
                    clear_xgif_3, clear_xgif_2, clear_xgif_1, clear_xgif_0};
  wire [127:0] st_w = {xgif_status, 1'b0};

  wire in_cont = (cpu_state == CONT);
  wire op_mon  = (op_code[15:11] == 5'b00000);           // monadic group prefix
  wire op_sifr = in_cont && op_mon && op_code[7:0] == 8'hF7;  // SIF RS
  wire op_par  = in_cont && op_mon && op_code[7:0] == 8'hF5;  // PAR RD
  wire op_tfrc = in_cont && op_mon && op_code[7:0] == 8'hF8;  // TFR RD,CCR
  wire op_tccr = in_cont && op_mon && op_code[7:0] == 8'hF9;  // TFR CCR,RS
  wire op_ssem = in_cont && op_mon && (op_code[7:0] == 8'hF2 || op_code[7:0] == 8'hF3);

  wire [15:0] xr  [1:7];
  wire [1:0]  wxr [1:7];
  assign xr[1] = xgr1; assign xr[2] = xgr2; assign xr[3] = xgr3; assign xr[4] = xgr4;
  assign xr[5] = xgr5; assign xr[6] = xgr6; assign xr[7] = xgr7;
  assign wxr[1] = write_xgr1; assign wxr[2] = write_xgr2; assign wxr[3] = write_xgr3;
  assign wxr[4] = write_xgr4; assign wxr[5] = write_xgr5; assign wxr[6] = write_xgr6;
  assign wxr[7] = write_xgr7;

  wire pc_host_wr  = |write_xgpc && host_ok;
  wire ccr_host_wr = write_xgccr && host_ok;

  // ===========================================================================
  // Reset values (spec 5.3: XGCHID, XGCCR, XGPC, XGR*, XGIF reset to zero)
  // ===========================================================================
  a_rst_state: assert property ($past(!async_rst_b) |->
      cpu_state == IDLE && chid_sm == CHID_IDLE && !debug_active && !cmd_dbg &&
      !software_error && op_code == 16'h0);
  a_rst_xgchid: assert property ($past(!async_rst_b) |-> xgchid == 7'h0);
  a_rst_ccr:    assert property ($past(!async_rst_b) |-> flags == 4'h0);
  a_rst_pc:     assert property ($past(!async_rst_b) |-> program_counter == 16'h0);
  a_rst_xgr:    assert property ($past(!async_rst_b) |->
      xgr1 == 0 && xgr2 == 0 && xgr3 == 0 && xgr4 == 0 && xgr5 == 0 && xgr6 == 0 && xgr7 == 0);
  a_rst_xgif:   assert property ($past(!async_rst_b) |-> xgif_status == '0);

  // ===========================================================================
  // State machine (spec 4.4 thread lifecycle)
  // ===========================================================================
  // Only the defined states are ever reached (W_STORE and 14/15 are unused).
  a_fsm_legal: assert property (cpu_state inside {IDLE, CONT, S_STALL, W_LOAD, B_LOAD,
      BREAK, BREAK_2, LD_INST, DEBUG, BOOT_1, BOOT_2, BOOT_3, CHG_CHID});
  // The state only advances on a memory acknowledge, a debug channel-change
  // auto-advance, or when the module is disabled.
  a_fsm_stall: assert property (xge && !mem_req_ack && chid_sm == CHID_IDLE |=> $stable(cpu_state));
  // Successor sets of each state.
  a_fsm_idle_succ:  assert property (cpu_state == IDLE    |=> cpu_state inside {IDLE, BOOT_1});
  a_fsm_boot1_succ: assert property (cpu_state == BOOT_1  |=> cpu_state inside {BOOT_1, BOOT_2});
  a_fsm_boot2_succ: assert property (cpu_state == BOOT_2  |=> cpu_state inside {BOOT_2, BOOT_3});
  a_fsm_boot3_succ: assert property (cpu_state == BOOT_3  |=> cpu_state inside {BOOT_3, CONT, LD_INST});
  a_fsm_stall_succ: assert property (cpu_state inside {S_STALL, W_LOAD, B_LOAD} |=>
      cpu_state == $past(cpu_state) || cpu_state inside {CONT, LD_INST});
  a_fsm_cont_succ:  assert property (cpu_state == CONT |=> cpu_state inside
      {CONT, LD_INST, BREAK, IDLE, S_STALL, B_LOAD, W_LOAD, DEBUG});
  a_fsm_brk_succ:   assert property (cpu_state == BREAK   |=> cpu_state inside {BREAK, IDLE, BREAK_2, CHG_CHID});
  a_fsm_brk2_succ:  assert property (cpu_state == BREAK_2 |=> cpu_state inside {BREAK_2, LD_INST});
  a_fsm_ldi_succ:   assert property (cpu_state == LD_INST |=> cpu_state inside {LD_INST, DEBUG});
  a_fsm_dbg_succ:   assert property (cpu_state == DEBUG   |=> cpu_state inside {DEBUG, IDLE, CONT, LD_INST, CHG_CHID});
  a_fsm_chg_succ:   assert property (cpu_state == CHG_CHID |=> cpu_state inside {CHG_CHID, IDLE, BOOT_1});

  // spec 4.4 Idle/scheduling: idle until an enabled, non-debug request exists.
  a_idle_hold:  assert property (cpu_state == IDLE && !start_req |=> cpu_state == IDLE);
  a_idle_start: assert property (cpu_state == IDLE && start_req && mem_req_ack |=> cpu_state == BOOT_1);
  // While idle the core requests the bus exactly when a thread can start.
  a_idle_no_bus: assert property (cpu_state == IDLE |-> mem_access == start_req);
  // Disabling the module returns waiting states to IDLE.
  a_disable_idle: assert property (!xge && cpu_state inside {IDLE, BREAK, DEBUG, CHG_CHID} |=> cpu_state == IDLE);

  // ===========================================================================
  // Boot / vector fetch (spec 4.4: XGVBR + XGCHID -> initial PC and R1)
  // ===========================================================================
  a_boot1_addr: assert property (cpu_state == BOOT_1 |->
      xgate_address == 16'({xgvbr, 1'b0} + {7'b0, xgchid, 2'b00}));
  a_boot2_addr: assert property (cpu_state == BOOT_2 |->
      xgate_address == 16'({xgvbr, 1'b0} + {7'b0, xgchid, 2'b00} + 16'd2));
  // Vector fetches are reads that request the bus.
  a_boot_read: assert property (cpu_state inside {BOOT_1, BOOT_2} |->
      mem_access && !write_mem_strb_l && !write_mem_strb_h);
  // The data buffer captures each vector word and holds otherwise.
  a_boot_capture: assert property (cpu_state inside {BOOT_1, BOOT_2} && mem_req_ack |=>
      load_data == $past(read_mem_data));
  a_load_data_hold: assert property (!mem_req_ack |=> $stable(load_data));
  // The first vector word becomes the PC ...
  a_boot_pc: assert property (cpu_state == BOOT_2 && mem_req_ack && !pc_host_wr |=>
      program_counter == $past(load_data));
  // ... the second vector word becomes R1 ...
  a_boot_r1: assert property (cpu_state == BOOT_3 && mem_req_ack && !(|write_xgr1 && host_ok) |=>
      xgr1 == $past(load_data));
  // ... and the first instruction is fetched in BOOT_3.
  a_boot_op: assert property (cpu_state == BOOT_3 && mem_req_ack |=> op_code == $past(read_mem_data));
  // Instruction fetch / wait states drive the PC on the address bus.
  a_pc_on_bus: assert property (cpu_state inside {IDLE, BOOT_3, S_STALL, W_LOAD, B_LOAD,
      BREAK, BREAK_2, LD_INST, DEBUG, CHG_CHID} |-> xgate_address == program_counter);
  // Memory writes only happen while executing an instruction.
  a_store_in_cont: assert property (write_mem_strb_l || write_mem_strb_h |-> cpu_state == CONT);

  // ===========================================================================
  // XGCHID (spec 5.2: active channel; host write only while debug active)
  // ===========================================================================
  a_chid_track: assert property (cpu_state == IDLE && !(write_xgchid && debug_active) |=>
      xgchid == $past(int_req));
  a_chid_hold:  assert property (cpu_state != IDLE && !(write_xgchid && debug_active) |=> $stable(xgchid));
  a_chid_host:  assert property (write_xgchid && debug_active |=> xgchid == $past(perif_data[6:0]));

  // ===========================================================================
  // Host-writable core registers (spec 5.2 XGCCR, XGPC, XGR1..7)
  // ===========================================================================
  genvar gi;
  generate
    for (gi = 1; gi <= 7; gi++) begin : g_xgr
      a_xgr_host_hi: assert property (wxr[gi][1] && host_ok |=> xr[gi][15:8] == $past(perif_data[15:8]));
      a_xgr_host_lo: assert property (wxr[gi][0] && host_ok |=> xr[gi][7:0]  == $past(perif_data[7:0]));
      // A host write has priority: the unselected lane keeps its value.
      a_xgr_host_keep_hi: assert property (wxr[gi] == 2'b01 && host_ok |=> $stable(xr[gi][15:8]));
      a_xgr_host_keep_lo: assert property (wxr[gi] == 2'b10 && host_ok |=> $stable(xr[gi][7:0]));
      // No accepted host write and no register-writing execution step -> hold.
      a_xgr_hold: assert property (!(|wxr[gi] && host_ok) &&
          (!mem_req_ack || !(cpu_state inside {BOOT_3, CONT, W_LOAD, B_LOAD})) |=> $stable(xr[gi]));
      // TFR RD,CCR: CCR => RD[3:0], 0 => RD[15:4].
      a_tfr_rd_ccr: assert property (op_tfrc && mem_req_ack && op_code[10:8] == 3'(gi) &&
          !(|wxr[gi] && host_ok) |=> xr[gi] == {12'h000, $past(flags)});
      // NOP leaves all data registers unchanged.
      a_nop_xgr: assert property (in_cont && op_code == OP_NOP && !(|wxr[gi] && host_ok) |=> $stable(xr[gi]));
    end
  endgenerate

  // XGPC host write (byte lanes) and hold.
  a_pc_host_hi: assert property (write_xgpc[1] && host_ok |=> program_counter[15:8] == $past(perif_data[15:8]));
  a_pc_host_lo: assert property (write_xgpc[0] && host_ok |=> program_counter[7:0]  == $past(perif_data[7:0]));
  a_pc_host_keep_hi: assert property (write_xgpc == 2'b01 && host_ok |=> $stable(program_counter[15:8]));
  a_pc_host_keep_lo: assert property (write_xgpc == 2'b10 && host_ok |=> $stable(program_counter[7:0]));
  a_pc_hold: assert property (!pc_host_wr &&
      (!mem_req_ack || cpu_state inside {IDLE, BOOT_1, BREAK, LD_INST, DEBUG, CHG_CHID}) |=>
      $stable(program_counter));

  // XGCCR host write and hold.
  a_ccr_host: assert property (ccr_host_wr |=> flags == $past(perif_data[3:0]));
  a_ccr_hold: assert property (!ccr_host_wr && (!mem_req_ack || cpu_state != CONT) |=> $stable(flags));

  // Instruction register only changes on an acknowledged fetch.
  a_op_hold: assert property (!mem_req_ack || cpu_state inside {IDLE, BOOT_1, BOOT_2, BREAK, BREAK_2, CHG_CHID}
      |=> $stable(op_code));

  // ===========================================================================
  // Instructions
  // ===========================================================================
  // NOP: PC advances by one instruction word, flags unchanged.
  a_nop_pc: assert property (in_cont && op_code == OP_NOP && mem_req_ack && !cmd_dbg && !pc_host_wr |=>
      program_counter == 16'($past(program_counter) + 16'd2));
  a_nop_ccr: assert property (in_cont && op_code == OP_NOP && !ccr_host_wr |=> $stable(flags));
  // BRK: enter BREAK with the PC pointing back at the BRK instruction.
  a_brk_state: assert property (in_cont && op_code == OP_BRK && mem_req_ack |=> cpu_state == BREAK);
  a_brk_pc: assert property (in_cont && op_code == OP_BRK && mem_req_ack && !pc_host_wr |=>
      program_counter == 16'($past(program_counter) - 16'd2));
  // BRK sets debug mode (spec 4.6) ...
  a_brk_dbg: assert property (in_cont && op_code == OP_BRK && !xgdbg_clear |=> debug_active);
  // ... and, with the break interrupt enabled, the software error (spec 4.7).
  a_brk_swerr: assert property (in_cont && op_code == OP_BRK && brk_irq_ena |=> software_error);
  // RTS returns to the scheduler (spec 4.4).
  a_rts_idle: assert property (in_cont && op_code == OP_RTS && (mem_req_ack || !xge) |=> cpu_state == IDLE);
  // SIF: sets the interrupt flag of the current channel unless that flag bank
  // is being cleared by the host in the same cycle.
  a_sif_set: assert property (in_cont && op_code == OP_SIF && xgchid != 7'd0 && !clr[xgchid[6:4]] |=>
      st_w[$past(xgchid)]);
  // SIF RS: sets the flag of channel RS[6:0].
  a_sifr_set: assert property (op_sifr && rd_data[6:0] != 7'd0 && !clr[rd_data[6:4]] |=>
      st_w[$past(rd_data[6:0])]);
  // PAR RD: C = odd parity of RD, Z = (RD == 0), N = V = 0.
  a_par_flags: assert property (op_par && mem_req_ack && !ccr_host_wr |=>
      carry_flag == ^$past(rd_data) && zero_flag == ($past(rd_data) == 16'h0) &&
      !negative_flag && !overflow_flag);
  // TFR CCR,RS: RS[3:0] => CCR.
  a_tfr_ccr_rs: assert property (op_tccr && mem_req_ack && !ccr_host_wr |=> flags == $past(rd_data[3:0]));
  // SSEM: carry reports whether the semaphore is (now) locked by the RISC.
  a_ssem_carry: assert property (op_ssem && mem_req_ack && !ccr_host_wr |=> carry_flag == $past(semaph_stat));
  // Illegal op code: enter DEBUG, set debug mode and the software error.
  a_opcerr_state: assert property (op_code_error && mem_req_ack |=> cpu_state == DEBUG);
  a_opcerr_flags: assert property (op_code_error && !xgdbg_clear |=> debug_active && software_error);

  // ===========================================================================
  // Interrupt flags XGIF (spec 5.2: set by SIF, write-1-to-clear by host)
  // ===========================================================================
  // New flags appear only while an instruction is executing ...
  a_xgif_rise_cont: assert property ((xgif_status & ~$past(xgif_status)) != '0 |-> $past(cpu_state == CONT));
  // ... and at most one flag is set per cycle.
  a_xgif_rise_one: assert property ($onehot0(xgif_status & ~$past(xgif_status)));
  generate
    for (gi = 0; gi < 8; gi++) begin : g_xgif
      // Without a clear for this bank no flag falls.
      a_xgif_no_fall: assert property (!clr[gi] |=> ($past(st_w[16*gi +: 16]) & ~st_w[16*gi +: 16]) == 16'h0);
      // With a clear: written ones clear, zeros leave flags unchanged; the
      // clear has priority over a SIF to the same bank in the same cycle.
      a_xgif_clear: assert property (clr[gi] |=> st_w[16*gi +: 16] == $past(st_w[16*gi +: 16] & ~clear_xgif_data));
    end
  endgenerate

  // ===========================================================================
  // Software error interrupt (spec 4.7)
  // ===========================================================================
  a_swerr_hold:  assert property (software_error && !xgsweif_c |=> software_error);
  // XGSWEIF clear removes the error when no new error source is active.
  a_swerr_clear: assert property (software_error && xgsweif_c &&
      cpu_state inside {IDLE, BREAK, CHG_CHID, BOOT_1, BOOT_2} |=> !software_error);
  // Errors only arise from instruction fetch/execution states.
  a_swerr_rise: assert property ($rose(software_error) |->
      $past(cpu_state inside {CONT, S_STALL, W_LOAD, B_LOAD, BOOT_3, BREAK_2, LD_INST, DEBUG}));
  // xg_sw_irq is the latched error gated by XGIE.
  a_swirq_gated: assert property (xg_sw_irq |-> software_error && xgie);
  a_swirq_on:    assert property (software_error && xgie |-> xg_sw_irq);

  // ===========================================================================
  // Debug mode (spec 4.6)
  // ===========================================================================
  a_dbg_clear: assert property (xgdbg_clear |=> !debug_active);
  a_dbg_hold:  assert property (debug_active && !xgdbg_clear |=> debug_active);
  a_dbg_rise:  assert property ($rose(debug_active) |->
      $past(cmd_dbg || cpu_state inside {CONT, S_STALL, W_LOAD, B_LOAD, BOOT_3, BREAK_2}));
  // debug_ack is exactly the rising edge of debug_active.
  a_dbg_ack_edge: assert property ($rose(debug_active) |-> debug_ack);
  a_dbg_ack_only: assert property (debug_ack |-> $rose(debug_active));
  // Pending host debug request is dropped once a debug state is reached.
  a_cmd_dbg_done: assert property (cpu_state inside {LD_INST, DEBUG} |=> !cmd_dbg);
  // Single-step pulse: rising edge of XGSS or leaving debug mode.
  a_ss_xgss:  assert property ($rose(xgss) |-> single_step);
  a_ss_exit:  assert property ($fell(debug_active) |-> single_step);
  a_ss_cause: assert property (single_step |-> $rose(xgss) || $fell(debug_active));

  // DEBUG state: waits for single step / debug exit / PC change / channel change.
  a_dbg_wait: assert property (cpu_state == DEBUG && xge && debug_active && !ss_mem_ack &&
      !cmd_change_pc && chid_sm != CHID_WAIT |=> cpu_state == DEBUG);
  a_dbg_run:  assert property (cpu_state == DEBUG && xge &&
      (ss_mem_ack || (!debug_active && (mem_req_ack || chid_sm != CHID_IDLE))) |=> cpu_state == CONT);
  a_dbg_newpc: assert property (cpu_state == DEBUG && xge && debug_active && !ss_mem_ack &&
      cmd_change_pc && (mem_req_ack || chid_sm != CHID_IDLE) |=> cpu_state == LD_INST);
  a_dbg_chg: assert property (cpu_state == DEBUG && xge && debug_active && !ss_mem_ack &&
      !cmd_change_pc && chid_sm == CHID_WAIT |=> cpu_state == CHG_CHID);
  // BREAK state: waits for single step / debug exit / channel change.
  a_brk_wait: assert property (cpu_state == BREAK && xge && debug_active && !ss_mem_ack &&
      chid_sm != CHID_WAIT |=> cpu_state == BREAK);
  a_brk_step: assert property (cpu_state == BREAK && xge && ss_mem_ack |=> cpu_state == BREAK_2);
  a_brk_chg:  assert property (cpu_state == BREAK && xge && debug_active && !ss_mem_ack &&
      chid_sm == CHID_WAIT |=> cpu_state == CHG_CHID);
  // CHG_CHID: re-boot the new channel on single step or debug exit.
  a_chg_wait: assert property (cpu_state == CHG_CHID && xge && debug_active && !ss_mem_ack |=>
      cpu_state == CHG_CHID);
  a_chg_boot: assert property (cpu_state == CHG_CHID && xge && ss_mem_ack |=> cpu_state == BOOT_1);

  // Channel-change debug sequencer
  a_chsm_legal: assert property (chid_sm != 2'b01);
  a_chsm_idle:  assert property (chid_sm == CHID_IDLE && !(write_xgchid && debug_active) |=> chid_sm == CHID_IDLE);
  a_chsm_start: assert property (chid_sm == CHID_IDLE && write_xgchid && debug_active |=> chid_sm == CHID_TEST);
  a_chsm_test:  assert property (chid_sm == CHID_TEST |=> chid_sm != CHID_TEST);
  a_chsm_done:  assert property (chid_sm == CHID_WAIT && cpu_state inside {IDLE, CHG_CHID} |=> chid_sm == CHID_IDLE);
  a_chsm_wait:  assert property (chid_sm == CHID_WAIT && !(cpu_state inside {IDLE, CHG_CHID}) |=> chid_sm == CHID_WAIT);

endmodule

bind xgate_risc xgate_risc_sva #(.MAX_CHANNEL(MAX_CHANNEL)) u_xgate_risc_sva (.*);
