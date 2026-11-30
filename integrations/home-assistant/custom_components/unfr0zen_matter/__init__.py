"""Use the existing Matter client; no MQTT, extra device subscription or polling."""
import logging
from matter_server.common.models import EventType
from homeassistant.config_entries import ConfigEntryState
from homeassistant.const import Platform
from homeassistant.core import callback
from homeassistant.exceptions import ConfigEntryNotReady
from homeassistant.helpers.update_coordinator import DataUpdateCoordinator
from .const import ATTR_PATH, DOMAIN, FIELDS
from .decode import decode

_LOGGER = logging.getLogger(__name__)
PLATFORMS = [Platform.SENSOR, Platform.BINARY_SENSOR]

class DiagnosticsCoordinator(DataUpdateCoordinator):
    def __init__(self, hass, entry, client):
        super().__init__(hass, _LOGGER, name=DOMAIN, config_entry=entry, update_interval=None)
        self.node_id = entry.data["node_id"]
        self.client = client
        self.identity = f"{entry.data['matter_entry']}:{self.node_id}"
        self.device_name = entry.title
        self.online = False
        self.seen = {key for key, (_, _, _, optional) in FIELDS.items() if not optional}

    @callback
    def accept(self, raw, available):
        decoded = decode(raw)
        self.online = bool(available and decoded is not None)
        if decoded is None:
            self.async_set_updated_data({})
            return
        values, seen = decoded
        self.seen.update(seen)
        self.async_set_updated_data(values)

    @callback
    def refresh_node(self, node):
        self.accept(node.node_data.attributes.get(ATTR_PATH), node.available)

async def async_setup_entry(hass, entry):
    matter_entry = hass.config_entries.async_get_entry(entry.data["matter_entry"])
    if matter_entry is None or matter_entry.state is not ConfigEntryState.LOADED:
        raise ConfigEntryNotReady("The existing Matter integration must be loaded")
    client = matter_entry.runtime_data.adapter.matter_client
    coordinator = DiagnosticsCoordinator(hass, entry, client)
    entry.runtime_data = coordinator
    node = next((n for n in client.get_nodes() if n.node_id == coordinator.node_id), None)
    if node is None:
        raise ConfigEntryNotReady("The selected Matter node has not been interviewed")

    @callback
    def on_attribute(event, value):
        # The client signals raw vendor attributes even when its typed cluster
        # model does not know the vendor schema. Do not read from the device.
        current = next((n for n in client.get_nodes() if n.node_id == coordinator.node_id), None)
        coordinator.accept(value, current is not None and current.available)

    @callback
    def on_node(event, updated):
        coordinator.refresh_node(updated)

    @callback
    def unavailable(event, data):
        coordinator.accept(None, False)

    entry.async_on_unload(client.subscribe_events(on_attribute, event_filter=EventType.ATTRIBUTE_UPDATED,
        node_filter=node.node_id, attr_path_filter=ATTR_PATH))
    for event in (EventType.NODE_UPDATED, EventType.NODE_ADDED):
        entry.async_on_unload(client.subscribe_events(on_node, event_filter=event, node_filter=node.node_id))
    entry.async_on_unload(client.subscribe_events(unavailable, event_filter=EventType.NODE_REMOVED, node_filter=node.node_id))
    entry.async_on_unload(client.subscribe_events(unavailable, event_filter=EventType.SERVER_SHUTDOWN))
    coordinator.refresh_node(node)
    await hass.config_entries.async_forward_entry_setups(entry, PLATFORMS)
    return True

async def async_unload_entry(hass, entry):
    return await hass.config_entries.async_unload_platforms(entry, PLATFORMS)
