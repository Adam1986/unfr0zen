//! Read-only vendor diagnostics for Matter controllers that understand the
//! test vendor's cluster. Standard temperature endpoints are served separately.
use std::sync::Arc;
use rs_matter::dm::{Access, Attribute, Cluster, Dataver, Handler, MatchContext, NonBlockingHandler,
    Quality, ReadContext, ReadReply, Reply};
use rs_matter::error::{Error, ErrorCode};
use rs_matter::{attributes, with};
use super::Nest;

pub const CLUSTER: Cluster<'static> = Cluster {
    id: ((crate::package::VENDOR as u32) << 16) | 0xfc02,
    revision: 1,
    feature_map: 0,
    attributes: attributes!(Attribute::new(0, Access::RV, Quality::NONE)),
    commands: &[],
    events: &[],
    with_attrs: with!(all),
    with_cmds: with!(all),
    with_events: with!(all),
};

pub struct Diagnostics {
    pub dataver: Dataver,
    pub nest: Arc<Nest>,
}

impl Handler for Diagnostics {
    fn read(&self, ctx: impl ReadContext, reply: impl ReadReply) -> Result<(), Error> {
        let attr = ctx.attr();
        if let Some(writer) = reply.with_dataver(self.dataver.get())? {
            if attr.is_system() {
                return CLUSTER.read(attr, writer);
            }
            if attr.attr_id != 0 { return Err(ErrorCode::AttributeNotFound.into()); }
            let view = self.nest.view();
            let fields: crate::json::Fields = view.state.into_iter().filter(|(key, _)| key.starts_with("opentherm_")).collect();
            let json = serde_json::Value::Object(fields).to_string();
            writer.set(json.as_str())
        } else { Ok(()) }
    }
    fn bump_dataver(&self, ctx: impl MatchContext) {
        if ctx.cluster().map(|c| c == CLUSTER.id).unwrap_or(true) { self.dataver.changed(); }
    }
}
impl NonBlockingHandler for Diagnostics {}
