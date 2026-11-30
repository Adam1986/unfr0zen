"""Read-only entities backed by the existing Matter subscription."""
from homeassistant.core import callback
from homeassistant.helpers.device_registry import DeviceInfo
from homeassistant.helpers.update_coordinator import CoordinatorEntity
from .const import DOMAIN, FIELDS

class DiagnosticEntity(CoordinatorEntity):
    _attr_has_entity_name = True
    _attr_should_poll = False

    def __init__(self, coordinator, key):
        super().__init__(coordinator)
        self.key = key
        self._attr_name = FIELDS[key][0]
        self._attr_unique_id = f"{coordinator.identity}:{key}"
        self._attr_device_info = DeviceInfo(identifiers={(DOMAIN, coordinator.identity)},
            name=f"{coordinator.device_name} – OpenTherm", manufacturer="Google Nest", model="OpenTherm boiler")

    @property
    def value(self):
        return (self.coordinator.data or {}).get(self.key)

    @property
    def available(self):
        return self.coordinator.online and self.value is not None

def setup_entities(entry, add_entities, entity_class, binary):
    coordinator = entry.runtime_data
    added = set()

    @callback
    def discover():
        keys = [key for key, (_, _, kind, _) in FIELDS.items()
            if (kind == "bool") == binary and key in coordinator.seen and key not in added]
        added.update(keys)
        if keys:
            add_entities([entity_class(coordinator, key) for key in keys])

    discover()
    entry.async_on_unload(coordinator.async_add_listener(discover))
