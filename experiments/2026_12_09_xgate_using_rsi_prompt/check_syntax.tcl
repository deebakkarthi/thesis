set DESIGN_NAME xgate
clear -all


try {analyze -sv12 -f ${DESIGN_NAME}.f} on error {msg} {
	puts $msg
	exit 1
}

if { [ file exists ${DESIGN_NAME}_sva.f ] == 1 } {
	analyze -sv12 -f ${DESIGN_NAME}_sva.f
}

elaborate -top xgate_top -bbox 1
exit 0
