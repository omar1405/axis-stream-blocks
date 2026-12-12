# Vivado out-of-context synthesis + place + route for one PPA configuration.
# Environment: PPA_TOP PPA_CLK PPA_PARAMS PPA_FILES VIVADO_PART
set top    $env(PPA_TOP)
set clk_ns $env(PPA_CLK)
set part   $env(VIVADO_PART)

set_part $part
foreach f [split [string trim $env(PPA_FILES)]] {
    if {[string match *.sv $f]} { read_verilog -sv $f } else { read_verilog $f }
}

set generics {}
if {$env(PPA_PARAMS) ne ""} {
    foreach kv [split $env(PPA_PARAMS) ","] { lappend generics -generic $kv }
}

synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt {*}$generics
# Clock ports: `clk`, or ports named <side>_clk / clk_<side> on a block with two
# clocks. Every clock gets the same period. Two clocks are declared
# asynchronous to each other, so the paths between them are not timed (see the
# README for the constraints a real design needs on those paths).
set clk_ports [get_ports -quiet -filter {DIRECTION == IN && (NAME == clk || NAME =~ *_clk || NAME =~ clk_*)}]
set io_out [get_ports -quiet -filter {DIRECTION == OUT}]
set groups {}
foreach cp $clk_ports {
    set cn [get_property NAME $cp]
    create_clock -name $cn -period $clk_ns $cp
    lappend groups -group $cn
}
if {[llength $clk_ports] > 1} { set_clock_groups -asynchronous {*}$groups }
# Time port-to-register and register-to-port paths too (zero external delay).
# With two clocks a port belongs to the clock that shares its prefix or suffix
# (s_tdata to s_clk, addr_a to clk_a).
foreach cp $clk_ports {
    set cn [get_property NAME $cp]
    if {$cn eq "clk"} {
        set pat "*"
    } elseif {[string match *_clk $cn]} {
        set pat "[string range $cn 0 end-3]*"
    } else {
        set pat "*[string range $cn 3 end]"
    }
    set ins  [get_ports -quiet -filter "DIRECTION == IN && NAME =~ $pat && NAME != clk && NAME !~ *_clk && NAME !~ clk_*"]
    set outs [get_ports -quiet -filter "DIRECTION == OUT && NAME =~ $pat"]
    if {[llength $ins]}  { set_input_delay  -clock $cn 0 $ins }
    if {[llength $outs]} { set_output_delay -clock $cn 0 $outs }
}
report_utilization    -file synth_util.rpt
opt_design
place_design
phys_opt_design
route_design
report_utilization    -file util.rpt
report_timing_summary -max_paths 5 -file timing.rpt
report_power          -file power.rpt
set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
set fp [open summary.txt w]
puts $fp "part $part"
puts $fp "clock_ns $clk_ns"
puts $fp "wns_ns $wns"
puts $fp "version [version -short]"
close $fp
