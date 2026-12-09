#!/usr/bin/env bash

if jg -no_gui -tcl ./check_syntax.tcl ;then
	echo "SYNTAX OK"
	exit 0
else
	echo "SYNTAX FAIL"
	exit 1
fi
