clear -all

check_cov -init -type all -model {branch toggle statement} -toggle_ports_only

analyze -sv12 -f ./xgate.f

analyze -sv12 -f ./xgate_sva.f

elaborate -top xgate_top   -create_related_covers {precondition witness}

clock wbs_clk_i -both_edges
clock risc_clk -both_edges
reset -max_iterations 1000 -expression {!arst_i}

# Run coverage analysis
check_cov -measure -type {coi stimuli proof bound} -time_limit 300s 

# ============================================================
# REPORTS
# ============================================================
# A) Formal Coverage 
check_cov -report -type formal \
  -report_file ./formal_coverage.rpt -force

# B) Stimuli Coverage 
check_cov -report -type stimuli \
  -report_file ./stimuli_coverage.rpt -force

# C) COI checker details
check_cov -report -type checker -checker_mode coi \
  -report_file ./checker_coi.rpt -force

# D) Proof-core checker details
check_cov -report -type checker  \
  -report_file ./checker_proof.rpt -force

# E) Property result summary (CRITICAL for mutation testing)
report -summary -force -result -file ./design.fpv.rpt

exit
