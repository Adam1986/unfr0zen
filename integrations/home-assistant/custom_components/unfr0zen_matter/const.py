"""Read-only diagnostics exposed by the Unfr0zen Matter test build."""
DOMAIN = "unfr0zen_matter"
CLUSTER = 0xFFF1FC02
ATTR_PATH = f"1/{CLUSTER}/0"
SERVER_LIST = "1/29/1"
# name, unit, kind, optional
FIELDS = {
    "opentherm_supply_write_ready": ("Supply Temperature Write Ready", None, "bool", True),
    "opentherm_supply_write_status": ("Supply Temperature Command Status", None, "text", True),
    "opentherm_supply_write_ready_reason": ("Supply Temperature Write Readiness", None, "text", True),
    "opentherm_modulation": ("Boiler Modulation", "%", "number", False),
    "opentherm_water_pressure": ("CH Water Pressure", "bar", "number", True),
    "opentherm_ch_active": ("Central Heating Active", None, "bool", False),
    "opentherm_dhw_active": ("DHW Active", None, "bool", True),
    "opentherm_source_on": ("Burner Active", None, "bool", False),
    "opentherm_fault": ("Boiler Fault", None, "bool", False),
    "opentherm_oem_fault_code": ("Boiler OEM Fault Code", None, "code", False),
    "opentherm_diagnostic_code": ("Boiler Diagnostic Code", None, "code", True),
    "opentherm_diagnostics_timestamp": ("Boiler Diagnostics Last Measured", None, "timestamp", False),
    "opentherm_control_timestamp": ("Requested Supply Temperature Last Calculated", None, "timestamp", False),
    "opentherm_ch_flow_temperature": ("Boiler Flow Temperature (CH)", "°C", "number", False),
    "opentherm_dhw_primary_flow_temperature": ("Boiler Flow Temperature (DHW)", "°C", "number", True),
    "opentherm_idle_flow_temperature": ("Boiler Flow Temperature (Idle)", "°C", "number", False),
    "opentherm_combined_flow_temperature": ("Boiler Flow Temperature (CH + DHW)", "°C", "number", True),
}
