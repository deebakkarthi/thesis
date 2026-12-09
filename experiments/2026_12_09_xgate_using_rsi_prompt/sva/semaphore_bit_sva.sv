// -----------------------------------------------------------------------------
// semaphore_bit_sva : XGSEM semaphore bit checker (risc_clk), bound to every
// semaphore_bit instance (8 per XGATE).
// Reset: async_rst_b = arst_i ^ ARST_LVL (spec 8).
// -----------------------------------------------------------------------------
module semaphore_bit_sva #(
  parameter NO_LOCK   = 2'b00,
  parameter RISC_LOCK = 2'b10,
  parameter HOST_LOCK = 2'b11
) (
  input logic       risc_clk,
  input logic       async_rst_b,
  input logic [1:0] semap_state,
  input logic       host_status,
  input logic       risc_status,
  input logic       risc_bit_sel,
  input logic       csem,
  input logic       ssem,
  input logic       host_wrt,
  input logic       host_bit_mask,
  input logic       host_bit
);

  default clocking @(posedge risc_clk); endclocking
  default disable iff (!async_rst_b);

  wire host_lock_req   = host_wrt && host_bit_mask && host_bit;   // XGSEM write, mask=1 data=1
  wire host_unlock_req = host_wrt && host_bit_mask && !host_bit;  // XGSEM write, mask=1 data=0
  wire risc_lock_req   = ssem && risc_bit_sel;                    // SSEM on this bit
  wire risc_unlock_req = csem && risc_bit_sel;                    // CSEM on this bit

  // spec 5.3: XGSEM resets to zero (unlocked).
  a_rst: assert property ($past(!async_rst_b) |-> semap_state == NO_LOCK && !host_status);
  // Only the three documented lock states are used.
  a_legal: assert property (semap_state inside {NO_LOCK, RISC_LOCK, HOST_LOCK});

  // spec 4.5: host lock request from NO_LOCK wins over a simultaneous RISC request.
  a_host_lock: assert property (semap_state == NO_LOCK && host_lock_req |=> semap_state == HOST_LOCK);
  a_risc_lock: assert property (semap_state == NO_LOCK && !host_lock_req && risc_lock_req |=>
      semap_state == RISC_LOCK);
  a_free_stay: assert property (semap_state == NO_LOCK && !host_lock_req && !risc_lock_req |=>
      semap_state == NO_LOCK);
  // A host lock can only be released by the host ...
  a_host_keep:    assert property (semap_state == HOST_LOCK && !host_unlock_req |=> semap_state == HOST_LOCK);
  a_host_release: assert property (semap_state == HOST_LOCK && host_unlock_req |=> semap_state == NO_LOCK);
  // ... and a RISC lock only by the RISC (CSEM).
  a_risc_keep:    assert property (semap_state == RISC_LOCK && !risc_unlock_req |=> semap_state == RISC_LOCK);
  a_risc_release: assert property (semap_state == RISC_LOCK && risc_unlock_req |=> semap_state == NO_LOCK);
  // Ownership never passes directly from one side to the other.
  a_no_steal: assert property (semap_state != NO_LOCK |=>
      semap_state == $past(semap_state) || semap_state == NO_LOCK);

  // RISC status (SSEM carry): 1 iff this bit is the SSEM target and the RISC
  // owns it now or obtains it in this cycle; 0 if the host owns it.
  a_risc_status_sel:  assert property (risc_status |-> risc_lock_req);
  a_risc_status_own:  assert property (risc_lock_req && semap_state == RISC_LOCK |-> risc_status);
  a_risc_status_get:  assert property (risc_lock_req && semap_state == NO_LOCK && !host_lock_req |-> risc_status);
  a_risc_status_host: assert property (semap_state == HOST_LOCK |-> !risc_status);
  a_risc_status_lost: assert property (semap_state == NO_LOCK && host_lock_req |-> !risc_status);

endmodule

bind semaphore_bit semaphore_bit_sva #(.NO_LOCK(NO_LOCK), .RISC_LOCK(RISC_LOCK), .HOST_LOCK(HOST_LOCK))
  u_semaphore_bit_sva (.*);
