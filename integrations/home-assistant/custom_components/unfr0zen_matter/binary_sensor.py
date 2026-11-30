"""Boiler activity and faults."""
from homeassistant.components.binary_sensor import BinarySensorDeviceClass, BinarySensorEntity
from .entity import DiagnosticEntity, setup_entities

class BoilerFlag(DiagnosticEntity, BinarySensorEntity):
    def __init__(self, coordinator, key):
        super().__init__(coordinator, key)
        self._attr_device_class = BinarySensorDeviceClass.PROBLEM if key == "opentherm_fault" else BinarySensorDeviceClass.RUNNING

    @property
    def is_on(self):
        return self.value

async def async_setup_entry(hass, entry, async_add_entities):
    setup_entities(entry, async_add_entities, BoilerFlag, True)
