# XDMA's user_reset_out asynchronously asserts the MIG system reset.  The MIG
# infrastructure synchronizes reset deassertion independently in each generated
# clock domain.  Recovery/removal timing from userclk2 to those asynchronous
# preset pins is therefore not a synchronous timing requirement.
#
# Keep this exception deliberately narrow: it only targets PRE pins inside the
# MIG instance and leaves every AXI/data CDC path timed by its owning IP.
set_false_path -from [get_clocks -quiet userclk2] \
  -to [get_pins -hierarchical -quiet -filter {
    REF_PIN_NAME == PRE && NAME =~ *mig_7series_0*
  }]
