"""Numerical and timestamp diagnostics."""
from homeassistant.components.sensor import SensorDeviceClass, SensorEntity, SensorStateClass
from homeassistant.helpers.entity import EntityCategory
from homeassistant.util.dt import parse_datetime
from .const import FIELDS
from .entity import DiagnosticEntity, setup_entities

class BoilerSensor(DiagnosticEntity, SensorEntity):
    def __init__(self, coordinator, key):
        super().__init__(coordinator, key)
        _, unit, kind, _ = FIELDS[key]
        self._attr_native_unit_of_measurement = unit
        if kind == "timestamp":
            self._attr_device_class = SensorDeviceClass.TIMESTAMP
            self._attr_entity_category = EntityCategory.DIAGNOSTIC
        elif kind in ("code", "text"):
            self._attr_entity_category = EntityCategory.DIAGNOSTIC
        else:
            self._attr_state_class = SensorStateClass.MEASUREMENT
            if unit == "°C":
                self._attr_device_class = SensorDeviceClass.TEMPERATURE
                self._attr_entity_registry_enabled_default = False
            elif unit == "bar":
                self._attr_device_class = SensorDeviceClass.PRESSURE

    @property
    def native_value(self):
        return parse_datetime(self.value) if FIELDS[self.key][2] == "timestamp" and self.value else self.value

async def async_setup_entry(hass, entry, async_add_entities):
    setup_entities(entry, async_add_entities, BoilerSensor, False)
