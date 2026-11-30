"""Choose a Nest already paired through HA's Matter integration."""
import voluptuous as vol
from homeassistant import config_entries
from homeassistant.config_entries import ConfigEntryState
from .const import DOMAIN, ATTR_PATH, CLUSTER, SERVER_LIST

def available_nodes(hass):
    choices = {}
    for entry in hass.config_entries.async_entries("matter"):
        if entry.state is not ConfigEntryState.LOADED:
            continue
        client = entry.runtime_data.adapter.matter_client
        for node in client.get_nodes():
            attrs = node.node_data.attributes
            servers = attrs.get(SERVER_LIST)
            if ATTR_PATH in attrs or (isinstance(servers, list) and CLUSTER in servers):
                choices[f"{entry.entry_id}:{node.node_id}"] = f"{node.name or 'Nest'} (Matter node {node.node_id})"
    return choices

class Unfr0zenMatterConfigFlow(config_entries.ConfigFlow, domain=DOMAIN):
    VERSION = 1

    async def async_step_user(self, user_input=None):
        choices = available_nodes(self.hass)
        if not choices:
            return self.async_abort(reason="no_nodes")
        if user_input is not None:
            target = user_input["target"]
            if target in choices:
                await self.async_set_unique_id(target)
                self._abort_if_unique_id_configured()
                matter_entry, node_id = target.rsplit(":", 1)
                return self.async_create_entry(title=choices[target], data={"matter_entry": matter_entry, "node_id": int(node_id)})
        return self.async_show_form(step_id="user", data_schema=vol.Schema({vol.Required("target"): vol.In(choices)}))
