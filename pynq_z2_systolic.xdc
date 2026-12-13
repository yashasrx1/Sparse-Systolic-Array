## Primary Physical Board Clock (125 MHz on Pin H16)
set_property -dict { PACKAGE_PIN H16   IOSTANDARD LVCMOS33 } [get_ports clk];
create_clock -add -name sys_clk_pin -period 8.000 -waveform {0.000 4.000} [get_ports clk];

## Derived 25 MHz Clock - Explicitly targeting BUFG primitive output pin
create_generated_clock -name clk_25mhz -source [get_ports clk] -divide_by 5 [get_pins bufg_inst/O];

## Active-Low Reset Button (BTN0 on Pin D19)
set_property -dict { PACKAGE_PIN D19   IOSTANDARD LVCMOS33 } [get_ports rst_n];

## Start Pulse Button (BTN1 on Pin D20)
set_property -dict { PACKAGE_PIN D20   IOSTANDARD LVCMOS33 } [get_ports start_pulse];

## Output LED Mappings for 4-bit Predicted Digit (LD0 - LD3 mapped to the 4 yellow LEDs)
set_property -dict { PACKAGE_PIN R14   IOSTANDARD LVCMOS33 } [get_ports {predicted_digit[0]}];
set_property -dict { PACKAGE_PIN P14   IOSTANDARD LVCMOS33 } [get_ports {predicted_digit[1]}];
set_property -dict { PACKAGE_PIN N16   IOSTANDARD LVCMOS33 } [get_ports {predicted_digit[2]}];
set_property -dict { PACKAGE_PIN M14   IOSTANDARD LVCMOS33 } [get_ports {predicted_digit[3]}];

## Status Flags (Mapped to the RGB LEDs LD4 and LD5)
set_property -dict { PACKAGE_PIN L15   IOSTANDARD LVCMOS33 } [get_ports m_axis_results_tvalid];
set_property -dict { PACKAGE_PIN M15   IOSTANDARD LVCMOS33 } [get_ports accel_done];