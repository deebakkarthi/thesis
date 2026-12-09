set DESIGN_NAME i2c
clear -all

check_cov -init -type coi -model all -toggle_no_ports

analyze -v2k -f ${DESIGN_NAME}.f

if { [ file exists ${DESIGN_NAME}_sva.f ] == 1 } {
	analyze -sv -f ${DESIGN_NAME}_sva.f
}

# Blackbox missing modules instead of erroring out
elaborate -bbox 1
clock wb_clk_i
reset wb_rst_i==1'b1

sanity_check -analyze simple_reset

prove -all -per_property_time_limit 1m -time_limit 5m

check_cov -measure -time_limit 5m

report -json -file ./metrics/[exec date +%Y%m%dT%H%M%S].json

exit
