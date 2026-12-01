//! Read-only OpenTherm telemetry from nlclient's event log and settings.
//! The diagnostic timestamp is the time of measurement, not of log flush.

use std::fs::File;
use std::io::{BufRead, BufReader, Seek};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::os::unix::fs::OpenOptionsExt;
use std::io::Write;
use std::time::Duration;

use serde_json::Value;

use crate::json::{num, Fields};

const POLL: Duration = Duration::from_secs(5);
// Diagnostics arrive about once a minute but can be buffered for several
// minutes. This is a freshness policy, not a guarantee of update frequency.
const MAX_AGE: i64 = 10 * 60;
const FUTURE_TOLERANCE: i64 = 30;

// Discovery evidence, not live measurements. The file stores only capability
// bits, never boiler values or command state. A missing sample cannot erase
// previously observed support.
const CAPABILITIES_PATH: &str = "/media/scratch/.unfr0zen/opentherm-capabilities-v1";
const RETURN: u8 = 1;
const PRESSURE: u8 = 2;
const DIAG_CODE: u8 = 4;
const DHW_TEMP: u8 = 8;
const DHW_ACTIVE: u8 = 16;
const COMBINED: u8 = 32;
const ALL_CAPABILITIES: u8 = RETURN | PRESSURE | DIAG_CODE | DHW_TEMP | DHW_ACTIVE | COMBINED;

fn measurement_bit(key: &str) -> u8 {
    match key {
        "opentherm_return_temperature" => RETURN,
        "opentherm_water_pressure" => PRESSURE,
        "opentherm_diagnostic_code" => DIAG_CODE,
        "opentherm_dhw_temperature" => DHW_TEMP,
        _ => 0,
    }
}

pub(crate) fn capability_bits(values: &Fields) -> u8 {
    let mut bits = 0;
    for key in ["opentherm_return_temperature", "opentherm_water_pressure",
                "opentherm_diagnostic_code", "opentherm_dhw_temperature"] {
        if values.get(key).is_some_and(Value::is_number) {
            bits |= measurement_bit(key);
        }
    }
    // OFF alone does not prove DHW is implemented.
    if values.get("opentherm_dhw_active").and_then(Value::as_bool) == Some(true) {
        bits |= DHW_ACTIVE;
    }
    if graph_index(values) == Some(3) { bits |= COMBINED; }
    bits
}

fn load_capabilities(path: &Path) -> Option<u8> {
    let data = std::fs::read(path).ok()?;
    if data.len() != 1 || data[0] & !ALL_CAPABILITIES != 0 { return None; }
    Some(data[0])
}

fn save_capabilities(path: &Path, bits: u8) -> std::io::Result<()> {
    let tmp = path.with_extension("tmp");
    // Only the single telemetry watcher writes this application-owned file.
    let _ = std::fs::remove_file(&tmp);
    let mut f = std::fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&tmp)?;
    let result = f.write_all(&[bits]).and_then(|_| f.sync_all())
        .and_then(|_| std::fs::rename(&tmp, path));
    if result.is_err() { let _ = std::fs::remove_file(&tmp); }
    result
}

pub const NUMBERS: [(&str, &str, &str, &str); 7] = [
    ("opentherm_max_supply_temperature", "Pro Setup Maximum Supply Temperature", "°C", "temperature"),
    ("opentherm_requested_flow_temperature", "Requested Supply Temperature", "°C", "temperature"),
    ("opentherm_flow_temperature", "Boiler Flow Temperature", "°C", "temperature"),
    ("opentherm_return_temperature", "Boiler Return Temperature", "°C", "temperature"),
    ("opentherm_dhw_temperature", "DHW Temperature", "°C", "temperature"),
    ("opentherm_modulation", "Boiler Modulation", "%", ""),
    ("opentherm_water_pressure", "CH Water Pressure", "bar", "pressure"),
];
pub const FLAGS: [(&str, &str, &str); 4] = [
    ("opentherm_ch_active", "Central Heating Active", "running"),
    ("opentherm_dhw_active", "DHW Active", "running"),
    ("opentherm_source_on", "Burner Active", "running"),
    ("opentherm_fault", "Boiler Fault", "problem"),
];
pub const CODES: [(&str, &str); 2] = [
    ("opentherm_oem_fault_code", "Boiler OEM Fault Code"),
    ("opentherm_diagnostic_code", "Boiler Diagnostic Code"),
];
pub const TIMES: [(&str, &str); 2] = [
    ("opentherm_diagnostics_timestamp", "Boiler Diagnostics Last Measured"),
    ("opentherm_control_timestamp", "Requested Supply Temperature Last Calculated"),
];

// Only the Gen 3 platform has been validated.
pub fn supported_platform(name: &str) -> bool { name == "diamond3" }

pub const GRAPH_NUMBERS: [(&str, &str); 4] = [
    ("opentherm_ch_flow_temperature", "Boiler Flow Temperature (CH)"),
    ("opentherm_dhw_primary_flow_temperature", "Boiler Flow Temperature (DHW)"),
    ("opentherm_idle_flow_temperature", "Boiler Flow Temperature (Idle)"),
    ("opentherm_combined_flow_temperature", "Boiler Flow Temperature (CH + DHW)"),
];

fn graph_index(values: &Fields) -> Option<usize> {
    match (values.get("opentherm_ch_active").and_then(Value::as_bool),
           values.get("opentherm_dhw_active").and_then(Value::as_bool)) {
        (Some(true), Some(false)) => Some(0),
        (Some(false), Some(true)) => Some(1),
        (Some(false), Some(false)) => Some(2),
        (Some(true), Some(true)) => Some(3),
        _ => None,
    }
}

fn graph_values(values: &mut Fields) {
    let selected = graph_index(values);
    let flow = values.get("opentherm_flow_temperature").cloned().unwrap_or(Value::Null);
    for (i, (key, _)) in GRAPH_NUMBERS.iter().enumerate() {
        values.insert((*key).into(), if selected == Some(i) { flow.clone() } else { Value::Null });
    }
}

pub fn enabled(dev: &Fields) -> bool {
    dev.get("heat_link_heat_type").and_then(Value::as_str) == Some("opentherm")
}

pub fn dhw_temperature_supported(dev: &Fields) -> bool {
    enabled(dev) && dev.get("has_hot_water_temperature").and_then(Value::as_bool) == Some(true)
        && dev.get("boiler_type").and_then(Value::as_str) == Some("combi")
}

fn empty_state() -> Fields {
    NUMBERS.iter().map(|(k, ..)| *k)
        .chain(GRAPH_NUMBERS.iter().map(|(k, ..)| *k))
        .chain(FLAGS.iter().map(|(k, ..)| *k))
        .chain(CODES.iter().map(|(k, ..)| *k))
        .chain(TIMES.iter().map(|(k, ..)| *k))
        .map(|k| (k.into(), Value::Null)).collect()
}

// A transaction-correlated native getter observation, not an optimistic
// command echo. Keep the generation and measurement time so a later
// physical setting event or nlclient restart can supersede it.
#[derive(Clone, Copy)]
struct NativeSupply {
    generation: crate::opentherm_supply::Generation,
    timestamp: i64,
    degrees: u32,
}

#[derive(Default)]
struct View {
    fields: Fields,
    supply_event_at: Option<i64>,
    native_supply: Option<NativeSupply>,
}
impl View {
    fn shown(&self, generation: Option<crate::opentherm_supply::Generation>, now: i64) -> Fields {
        let mut fields = self.fields.clone();
        if let Some(native) = self.native_supply.filter(|n|
            Some(n.generation) == generation && n.timestamp <= now
            && self.supply_event_at.is_none_or(|event| event <= n.timestamp)) {
            fields.insert("opentherm_max_supply_temperature".into(), num(native.degrees as f64));
        }
        fields
    }

    fn update(&mut self, next: Fields, event_at: Option<i64>, opentherm: bool) -> bool {
        let changed = self.fields != next || self.supply_event_at != event_at;
        self.fields = next;
        self.supply_event_at = event_at;
        if !opentherm || self.native_supply.is_some_and(|native| event_at.is_some_and(|event| event > native.timestamp)) {
            self.native_supply = None;
        }
        changed
    }
}

#[derive(Default)]
pub struct Watch {
    shown: Mutex<View>,
    capabilities: AtomicU8,
    discovery_ready: AtomicBool,
    cleanup_done: AtomicBool,
    listeners: Mutex<std::collections::BTreeMap<&'static str, Box<dyn Fn() + Send + Sync>>>,
}

impl Watch {
    pub fn on_change(&self, transport: &'static str, f: impl Fn() + Send + Sync + 'static) {
        self.listeners.lock().unwrap().insert(transport, Box::new(f));
    }

    pub(crate) fn notify(&self) {
        for f in self.listeners.lock().unwrap().values() { f(); }
    }

    pub fn shown(&self) -> Fields {
        let mut fields = empty_state();
        let view = self.shown.lock().unwrap();
        let generation = view.native_supply.and_then(|_| crate::opentherm_supply::current_generation());
        fields.extend(view.shown(generation, chrono::Utc::now().timestamp()));
        fields
    }

    pub(crate) fn combined_seen(&self) -> bool { self.capabilities.load(Ordering::Relaxed) & COMBINED != 0 }
    pub(crate) fn dhw_seen(&self) -> bool { self.capabilities.load(Ordering::Relaxed) & (DHW_ACTIVE | DHW_TEMP) != 0 }
    pub(crate) fn measurement_supported(&self, key: &str) -> bool {
        let bit = measurement_bit(key);
        bit == 0 || self.capabilities.load(Ordering::Relaxed) & bit != 0
    }
    pub(crate) fn learn_capabilities(&self, bits: u8) -> bool {
        let bits = bits & ALL_CAPABILITIES;
        self.capabilities.fetch_or(bits, Ordering::Relaxed) & bits != bits
    }
    pub(crate) fn discovery_ready(&self) -> bool { self.discovery_ready.load(Ordering::Acquire) }
    pub(crate) fn cleanup_done(&self) -> bool { self.cleanup_done.load(Ordering::Relaxed) }
    pub(crate) fn mark_cleanup_done(&self) { self.cleanup_done.store(true, Ordering::Relaxed); }

    pub(crate) fn record_native_supply(&self, generation: crate::opentherm_supply::Generation,
                                       timestamp: i64, degrees: u32) {
        let mut view = self.shown.lock().unwrap();
        if !(1..=100).contains(&degrees) { return; }
        if view.supply_event_at.is_some_and(|event| event > timestamp) { return; }
        if view.native_supply.is_some_and(|old| old.generation == generation && old.timestamp > timestamp) { return; }
        view.native_supply = Some(NativeSupply { generation, timestamp, degrees });
    }

    fn update(&self, next: Fields, event_at: Option<i64>, opentherm: bool) -> bool {
        self.shown.lock().unwrap().update(next, event_at, opentherm)
    }
}

#[derive(Debug, PartialEq)]
struct Sample {
    timestamp: i64,
    values: Fields,
}

#[derive(Default)]
struct Samples {
    schemas: Schemas,
    supply_setting: Option<(i64, Value)>,
    diagnostics: Option<Sample>,
    control: Option<Sample>,
    capabilities: u8,
}

fn decimal(s: &str) -> Value {
    s.parse::<f64>().ok().filter(|n| n.is_finite()).map_or(Value::Null, |n| num((n * 100.0).round() / 100.0))
}

fn flag(s: &str) -> Value {
    match s {
        "0" => false.into(),
        "1" => true.into(),
        _ => Value::Null,
    }
}

fn code(s: &str) -> Value {
    s.parse::<u32>().ok().map_or(Value::Null, Value::from)
}

fn timestamp(t: i64) -> Value {
    chrono::DateTime::from_timestamp(t, 0)
        .map_or(Value::Null, |d| d.to_rfc3339_opts(chrono::SecondsFormat::Secs, true).into())
}

fn fresh(t: i64, now: i64) -> bool {
    (-FUTURE_TOLERANCE..=MAX_AGE).contains(&now.saturating_sub(t))
}

// Native event declarations are JSON, followed by space-delimited records.
// Keep the schema per event: a new declaration supersedes the previous one.
// Never guess a layout from the number of tokens on unverified firmware.
const DIAG_EVENT: &str = "RemoteModulatingBoilerDiag";
const CONTROL_EVENT: &str = "RethinkStateResults";
const KNOWN_NATIVE_SHA256: &str =
    "d382a5571fa8d8e83016c7ee3ec7104560ffc4d63f57b041654d16ddfc5db12e";
const KNOWN_DIAG: &[&str] = &[
    "Timestamp", "FaultIndication", "CentralHeatingActive", "HotWaterActive", "SourceOn",
    "CoolingActive", "CentralHeating2Active", "DiagOrServiceIndication", "ServiceRequestRequired",
    "LockoutResetFault", "LowWaterPressureFault", "GasOrFlameOutFault", "AirPressureFault",
    "WaterOverTempFault", "OEMFaultCode", "RelativeModulationLevel", "CentralHeatingWaterPressure",
    "BoilerSupplyWaterOutTemp", "HotWaterTemperature", "OutdoorTemperature",
    "BoilerReturnWaterInTemp", "DiagnosticCode", "CurrentSense",
];
const KNOWN_CONTROL: &[&str] = &[
    "TargetTemperature", "LowerMaintenance", "UpperMaintenance", "LowerTargetTemperature",
    "UpperTargetTemperature", "TargetHumidity", "BoilerSetPoint", "BoilerTemperature",
    "IsPursuingManualTargetTemperature", "IsEnforcingCompressorToggleLockout",
    "IsEnforcingMinimumCycleTimeLockout", "FanMode", "InEmergencyHeatMode", "PowerOn",
    "isAnyWirePowered", "SetPointType", "RethinkStateCause", "ControllerName", "ActiveTemperature",
];

#[derive(Debug, PartialEq)]
struct Field {
    name: String,
    // None is used only for the exact previously validated native layout.
    kind: Option<Value>,
}

#[derive(Debug, PartialEq)]
struct Schema(Vec<Field>);

impl Schema {
    fn known(names: &[&str]) -> Self {
        Self(names.iter().map(|name| Field { name: (*name).into(), kind: None }).collect())
    }

    fn declaration(json: &str) -> Option<Self> {
        let value: Value = serde_json::from_str(json).ok()?;
        let fields = value.get("fields")?.as_array()?;
        if fields.is_empty() || fields.len() > 256 { return None; }
        let mut result: Vec<Field> = Vec::with_capacity(fields.len());
        for field in fields {
            let name = field.get("name")?.as_str()?;
            let kind = field.get("type")?;
            if name.is_empty() || result.iter().any(|f| f.name == name) { return None; }
            if !kind.is_string() && !kind.as_array().is_some_and(|a| !a.is_empty() && a.iter().all(Value::is_string)) {
                return None;
            }
            result.push(Field { name: name.into(), kind: Some(kind.clone()) });
        }
        Some(Self(result))
    }

    fn value<'a>(&self, words: &[&'a str], name: &str, kind: &str) -> Option<&'a str> {
        let i = self.0.iter().position(|f| f.name == name &&
            f.kind.as_ref().is_none_or(|k| {
                // A numeric field may be nullable, but not a string or a
                // union containing an unrelated type.
                k.as_str() == Some(kind) || k.as_array().is_some_and(|a|
                    a.iter().any(|v| v.as_str() == Some(kind)) &&
                    a.iter().all(|v| matches!(v.as_str(), Some("null")) || v.as_str() == Some(kind)))
            }))?;
        words.get(i).copied()
    }
}

#[derive(Default)]
struct Schemas {
    diagnostics: Option<Schema>,
    control: Option<Schema>,
}

impl Schemas {
    fn known() -> Self {
        Self { diagnostics: Some(Schema::known(KNOWN_DIAG)), control: Some(Schema::known(KNOWN_CONTROL)) }
    }

    fn slot(&mut self, diag: bool) -> &mut Option<Schema> {
        if diag { &mut self.diagnostics } else { &mut self.control }
    }
}

// Check once per watcher lifetime, not once per log line. The exact
// patched native executable tested on 6.4-8 is the only headerless fallback.
fn known_native() -> bool {
    use sha2::{Digest, Sha256};
    let mut hash = Sha256::new();
    if File::open("/nestlabs/sbin/nlclient").and_then(|mut f| std::io::copy(&mut f, &mut hash)).is_err() {
        return false;
    }
    let digest = hash.finalize().iter().map(|b| format!("{b:02x}")).collect::<String>();
    // This managed screen was linked against the same reviewed stock 6.4-8.
    // No changes to the native diagnostic event layout.
    digest == KNOWN_NATIVE_SHA256 ||
        digest == "659aa48b5a4b1c2a2e0b40f2e4633301c1985282959fe91698ade254c0dc13a1"
}

// Split a line without splitting a quoted string (e.g. ControllerName).
// A malformed quote invalidates the entire record rather than shifting data.
fn tokens(mut rest: &str) -> Option<Vec<&str>> {
    let mut words = Vec::new();
    loop {
        rest = rest.trim_start();
        if rest.is_empty() { return Some(words); }
        if words.len() >= 256 { return None; }
        let end = if rest.starts_with('"') {
            let mut escaped = false;
            let mut close = None;
            for (i, ch) in rest.char_indices().skip(1) {
                if escaped { escaped = false; continue; }
                match ch {
                    '\\' => escaped = true,
                    '"' => { close = Some(i + 1); break; }
                    _ => {}
                }
            }
            let end = close?;
            serde_json::from_str::<String>(&rest[..end]).ok()?;
            if rest[end..].chars().next().is_some_and(|c| !c.is_whitespace()) { return None; }
            end
        } else {
            let end = rest.find(char::is_whitespace).unwrap_or(rest.len());
            if rest[..end].contains('"') { return None; }
            end
        };
        words.push(&rest[..end]);
        rest = &rest[end..];
    }
}

fn event_parts(line: &str) -> Option<(&str, &str, &str)> {
    let (logged, rest) = line.split_once(char::is_whitespace)?;
    let (event, payload) = rest.trim_start().split_once(char::is_whitespace)?;
    Some((logged, event, payload.trim_start()))
}

fn parse(line: &str, schemas: &Schemas) -> Option<(bool, Sample)> {
    let (logged, event, payload) = event_parts(line)?;
    let (diag, schema) = match event {
        DIAG_EVENT => (true, schemas.diagnostics.as_ref()?),
        CONTROL_EVENT => (false, schemas.control.as_ref()?),
        _ => return None,
    };
    let f = tokens(payload)?;
    if f.len() != schema.0.len() { return None; }
    let get = |name, kind| schema.value(&f, name, kind);
    let mut values = Fields::new();
    let t = if diag {
        let t = get("Timestamp", "integer")?.parse::<i64>().ok()?;
        for (key, name) in [("opentherm_fault", "FaultIndication"),
                             ("opentherm_ch_active", "CentralHeatingActive"),
                             ("opentherm_dhw_active", "HotWaterActive"),
                             ("opentherm_source_on", "SourceOn")] {
            values.insert(key.into(), get(name, "integer").map_or(Value::Null, flag));
        }
        for (key, name) in [("opentherm_modulation", "RelativeModulationLevel"),
                             ("opentherm_water_pressure", "CentralHeatingWaterPressure"),
                             ("opentherm_flow_temperature", "BoilerSupplyWaterOutTemp"),
                             ("opentherm_dhw_temperature", "HotWaterTemperature"),
                             ("opentherm_return_temperature", "BoilerReturnWaterInTemp")] {
            values.insert(key.into(), get(name, "decimal").map_or(Value::Null, decimal));
        }
        for (key, name) in [("opentherm_oem_fault_code", "OEMFaultCode"),
                             ("opentherm_diagnostic_code", "DiagnosticCode")] {
            values.insert(key.into(), get(name, "integer").map_or(Value::Null, code));
        }
        graph_values(&mut values);
        t
    } else {
        let t = chrono::NaiveDateTime::parse_from_str(logged, "%Y-%m-%dT%H:%M:%S").ok()?.and_utc().timestamp();
        values.insert("opentherm_requested_flow_temperature".into(),
                      get("BoilerSetPoint", "decimal").map_or(Value::Null, decimal));
        t
    };
    Some((diag, Sample { timestamp: t, values }))
}

// The native Pro Setup setter records this event with one decimal Celsius
// value. Unlike a requested supply temperature, this is the configured limit.
fn supply_setting_event(line: &str) -> Option<(i64, Value)> {
    let mut words = line.split_whitespace();
    let logged = words.next()?;
    if words.next()? != "BoilerSupplySetTemp" { return None; }
    let t = chrono::NaiveDateTime::parse_from_str(logged, "%Y-%m-%dT%H:%M:%S").ok()?.and_utc().timestamp();
    let v = words.next()?.parse::<f64>().ok()?;
    if words.next().is_some() || !(0.0 < v && v <= 100.0) { return None; }
    Some((t, num((v * 1000.0).round() / 1000.0)))
}

// Reject saved events from before the current nlclient process. The proc
// start time is field 22, in clock ticks since boot (not wall-clock time).
fn process_start(stat: &str, boot: i64, ticks: i64) -> Option<i64> {
    if boot <= 0 || ticks <= 0 { return None; }
    let start = stat.rsplit_once(')')?.1.split_whitespace().nth(19)?.parse::<i64>().ok()?;
    if start < 0 { return None; }
    // Round up to avoid attributing a preceding process's same-second event.
    boot.checked_add(start.checked_add(ticks - 1)? / ticks)
}

fn nlclient_start() -> Option<i64> {
    let boot = std::fs::read_to_string("/proc/stat").ok()?.lines()
        .find_map(|l| l.strip_prefix("btime ")?.trim().parse::<i64>().ok())?;
    let ticks = unsafe { libc::sysconf(libc::_SC_CLK_TCK) } as i64;
    let mut started = None;
    for entry in std::fs::read_dir("/proc").ok()?.flatten() {
        if entry.file_name().to_string_lossy().parse::<u32>().is_err() { continue; }
        let proc = entry.path();
        if std::fs::read_link(proc.join("exe")).ok().as_deref() != Some(Path::new("/nestlabs/sbin/nlclient")) { continue; }
        let stat = std::fs::read_to_string(proc.join("stat")).ok()?;
        let candidate = process_start(&stat, boot, ticks)?;
        if started.is_some() { return None; }
        started = Some(candidate);
    }
    started
}

impl Samples {
    fn new(known: bool) -> Self {
        Self { schemas: if known { Schemas::known() } else { Schemas::default() }, ..Self::default() }
    }

    fn supply_maximum(&self, now: i64, started: Option<i64>, saved: Value) -> Value {
        match (&self.supply_setting, started) {
            (Some((t, v)), Some(start)) if *t >= start && *t <= now => v.clone(),
            _ => saved,
        }
    }

    fn line(&mut self, line: &str, now: i64) {
        if let Some((t, v)) = supply_setting_event(line) {
            if t <= now.saturating_add(FUTURE_TOLERANCE)
                && self.supply_setting.as_ref().is_none_or(|(old, _)| t >= *old || *old > now.saturating_add(FUTURE_TOLERANCE)) {
                self.supply_setting = Some((t, v));
            }
            return;
        }
        if let Some((_, event, payload)) = event_parts(line) {
            let diag = match event {
                "%RemoteModulatingBoilerDiag" => Some(true),
                "%RethinkStateResults" => Some(false),
                _ => None,
            };
            if let Some(diag) = diag {
                let next = Schema::declaration(payload);
                let slot = self.schemas.slot(diag);
                if *slot != next {
                    if let Some(schema) = &next {
                        crate::logf!("opentherm: {event} schema: {} fields", schema.0.len());
                    } else {
                        crate::logf!("opentherm: invalid {event} schema; ignoring records until valid declaration");
                    }
                    *slot = next;
                    // Do not continue presenting values decoded using a superseded layout.
                    if diag { self.diagnostics = None; } else { self.control = None; }
                }
                return;
            }
        }
        let Some((diag, sample)) = parse(line, &self.schemas) else { return; };
        // Ignore records implausibly far in the future, including after a
        // clock adjustment. Accept equal timestamps (control recalculations
        // can occur in the same second), in file order.
        if sample.timestamp > now.saturating_add(FUTURE_TOLERANCE) { return; }
        if diag {
            self.capabilities |= capability_bits(&sample.values);
        }
        let slot = if diag { &mut self.diagnostics } else { &mut self.control };
        if slot.as_ref().is_none_or(|old| sample.timestamp >= old.timestamp || old.timestamp > now.saturating_add(FUTURE_TOLERANCE)) {
            *slot = Some(sample);
        }
    }

    fn shown(&self, now: i64) -> Fields {
        let mut state = empty_state();
        for (sample, key) in [(&self.diagnostics, TIMES[0].0), (&self.control, TIMES[1].0)] {
            if let Some(sample) = sample {
                state.insert(key.into(), timestamp(sample.timestamp));
                if fresh(sample.timestamp, now) {
                    state.extend(sample.values.clone());
                }
            }
        }
        state
    }
}

fn maximum(settings: &[u8]) -> Value {
    crate::nlsettings::value(settings, "supplytemp")
        .and_then(|v| std::str::from_utf8(v).ok())
        .and_then(|v| v.parse::<u32>().ok())
        .filter(|v| *v > 0 && *v <= 100 * 65536)
        .map_or(Value::Null, |v| num(v as f64 / 65536.0))
}

struct Reader {
    inode: u64,
    dev: u64,
    reader: BufReader<File>,
}

impl Reader {
    fn open(path: &Path) -> Option<Self> {
        let file = File::open(path).ok()?;
        let metadata = file.metadata().ok()?;
        Some(Self { inode: metadata.ino(), dev: metadata.dev(), reader: BufReader::new(file) })
    }

    fn current(&mut self, path: &Path) -> bool {
        let Ok(position) = self.reader.stream_position() else { return false; };
        std::fs::metadata(path).is_ok_and(|m| m.ino() == self.inode && m.dev() == self.dev && m.len() >= position)
    }

    fn read(&mut self, samples: &mut Samples, now: i64) -> std::io::Result<()> {
        let mut line = Vec::new();
        loop {
            line.clear();
            let n = self.reader.read_until(b'\n', &mut line)?;
            if n == 0 { return Ok(()); }
            if !line.ends_with(b"\n") {
                self.reader.seek_relative(-(n as i64))?;
                return Ok(());
            }
            if let Ok(line) = std::str::from_utf8(&line) {
                samples.line(line, now);
            }
        }
    }
}

/// Shared by MQTT, Zigbee and Matter. No wake locks, boiler commands or settings writes.
pub fn watch(state: Arc<Watch>, path: PathBuf, settings: PathBuf, changed: impl Fn() + Send + Sync + 'static) {
    let cache = Path::new(CAPABILITIES_PATH);
    let mut saved_caps = load_capabilities(cache);
    if let Some(bits) = saved_caps { state.learn_capabilities(bits); }
    std::thread::spawn(move || {
        let mut reader: Option<Reader> = None;
        let known = known_native();
        let mut samples = Samples::new(known);
        let mut persist_retry = std::time::Instant::now();
        loop {
            let now = chrono::Utc::now().timestamp();
            let config = std::fs::read(&settings).unwrap_or_default();
            if crate::nlsettings::value(&config, "heatlinkheat") == Some(b"opentherm".as_slice()) {
                // Drain the old file before opening its replacement, unless
                // it was truncated. A buffered partial line is retried.
                if let Some(old) = reader.as_mut() {
                    if old.read(&mut samples, now).is_err() || !old.current(&path) {
                        reader = None;
                    }
                }
                if reader.is_none() {
                    reader = Reader::open(&path);
                    if let Some(new) = reader.as_mut() {
                        if new.read(&mut samples, now).is_err() { reader = None; }
                    }
                }
                let capabilities_new = state.learn_capabilities(samples.capabilities);
                // Don't clear retained entities until the first readable log
                // has been scanned. An absent log is not negative evidence.
                let ready_new = reader.is_some() && samples.diagnostics.is_some()
                    && !state.discovery_ready.swap(true, Ordering::AcqRel);
                let bits = state.capabilities.load(Ordering::Relaxed);
                if bits != saved_caps.unwrap_or(0) && std::time::Instant::now() >= persist_retry {
                    match save_capabilities(cache, bits) {
                        Ok(()) => saved_caps = Some(bits),
                        Err(e) => {
                            crate::logf!("opentherm capabilities: save failed: {e}");
                            persist_retry = std::time::Instant::now() + Duration::from_secs(60);
                        }
                    }
                }
                let started = nlclient_start();
                let limit = samples.supply_maximum(now, started, maximum(&config));
                let event_at = samples.supply_setting.as_ref()
                    .filter(|(t, _)| started.is_some_and(|start| *t >= start && *t <= now))
                    .map(|(t, _)| *t);
                let mut next = samples.shown(now);
                next.insert("opentherm_max_supply_temperature".into(), limit);
                let updated = state.update(next, event_at, true);
                if updated || capabilities_new || ready_new { changed(); state.notify(); }
            } else {
                reader = None;
                samples = Samples::new(known);
                // A failed/partial settings read is not a boiler change.
                // Clear evidence only for an explicit non-OpenTherm mode.
                let mut caps_changed = false;
                if crate::nlsettings::value(&config, "heatlinkheat").is_some() {
                    caps_changed = state.capabilities.swap(0, Ordering::Relaxed) != 0;
                    state.discovery_ready.store(false, Ordering::Release);
                    state.cleanup_done.store(false, Ordering::Relaxed);
                    if saved_caps.is_some() {
                        match std::fs::remove_file(cache) {
                            Ok(()) => saved_caps = None,
                            Err(e) if e.kind() == std::io::ErrorKind::NotFound => saved_caps = None,
                            Err(_) => {}
                        }
                    }
                }
                if state.update(empty_state(), None, false) || caps_changed { changed(); state.notify(); }
            }
            std::thread::sleep(POLL);
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    // Captured field values, with synthetic timestamps (no device identifiers).
    const DIAG: &str = "2026-01-01T00:00:00 RemoteModulatingBoilerDiag 1767225600 0 1 0 1 0 0 0 0 0 0 0 0 0 0 43.000000 - 50.500000 50.500000 - - - 0";
    const IDLE: &str = "2026-01-01T00:00:00 RemoteModulatingBoilerDiag 1767225600 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0.000000 - 65.399994 45.600006 - - - 0";
    const CONTROL: &str = "2026-01-01T00:00:00 RethinkStateResults 21.000 20.720 21.280 21.000 1000.000 -1.000 55.000 0.000 false false false 0 0 true true 0 21 \"CARBON\" 21.110";
    const T: i64 = 1767225600;

    #[test]
    fn opentherm_graph_categories_preserve_original_and_unknowns() {
        for (ch, dhw, expected) in [(Some(true), Some(false), Some(0)),
            (Some(false), Some(true), Some(1)), (Some(false), Some(false), Some(2)),
            (Some(true), Some(true), Some(3)), (None, Some(false), None),
            (Some(true), None, None), (None, Some(true), None), (None, None, None)] {
            let mut v = Fields::new();
            v.insert("opentherm_ch_active".into(), json!(ch));
            v.insert("opentherm_dhw_active".into(), json!(dhw));
            v.insert("opentherm_flow_temperature".into(), json!(54.5));
            graph_values(&mut v);
            assert_eq!(v["opentherm_flow_temperature"], json!(54.5));
            for (i, (key, _)) in GRAPH_NUMBERS.iter().enumerate() {
                assert_eq!(v[*key], if expected == Some(i) { json!(54.5) } else { Value::Null });
            }
            v.insert("opentherm_flow_temperature".into(), Value::Null);
            graph_values(&mut v);
            for (key, _) in GRAPH_NUMBERS { assert_eq!(v[key], Value::Null); }
        }
        let (_, s) = parse(DIAG, &Schemas::known()).unwrap();
        assert_eq!(s.values[GRAPH_NUMBERS[0].0], json!(50.5));
        let (_, s) = parse(IDLE, &Schemas::known()).unwrap();
        assert_eq!(s.values[GRAPH_NUMBERS[2].0], json!(65.4));
    }

    #[test]
    fn opentherm_capabilities_learn_only_valid_evidence_and_survive_missing_samples() {
        let mut samples = Samples::new(true);
        samples.line(DIAG, T);
        assert_eq!(samples.capabilities, DHW_TEMP);
        let mut values = Fields::new();
        values.insert("opentherm_return_temperature".into(), json!(42.5));
        values.insert("opentherm_water_pressure".into(), json!(0));
        values.insert("opentherm_diagnostic_code".into(), json!(0));
        values.insert("opentherm_dhw_active".into(), json!(true));
        values.insert("opentherm_ch_active".into(), json!(true));
        let watch = Watch::default();
        assert!(watch.learn_capabilities(samples.capabilities | capability_bits(&values)));
        assert!(watch.combined_seen() && watch.dhw_seen());
        for key in ["opentherm_return_temperature", "opentherm_water_pressure",
                    "opentherm_diagnostic_code", "opentherm_dhw_temperature"] {
            assert!(watch.measurement_supported(key));
        }
        assert!(!watch.learn_capabilities(capability_bits(&Fields::new())));
        assert!(watch.measurement_supported("opentherm_water_pressure"));
        let blank = Watch::default();
        assert!(!blank.measurement_supported("opentherm_water_pressure"));
        assert!(blank.measurement_supported("opentherm_flow_temperature"));
        assert!(!blank.dhw_seen());
    }

    #[test]
    fn opentherm_capability_cache_roundtrip_and_invalid_cache() {
        let dir = std::env::temp_dir().join(format!("nestlocal-ot-caps-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("caps");
        assert_eq!(load_capabilities(&file), None);
        save_capabilities(&file, RETURN | DHW_TEMP).unwrap();
        assert_eq!(load_capabilities(&file), Some(RETURN | DHW_TEMP));
        let watch = Watch::default();
        watch.learn_capabilities(load_capabilities(&file).unwrap());
        assert!(watch.measurement_supported("opentherm_return_temperature"));
        assert!(!watch.measurement_supported("opentherm_water_pressure"));
        std::fs::write(&file, [255]).unwrap();
        assert_eq!(load_capabilities(&file), None);
        std::fs::write(&file, [RETURN, PRESSURE]).unwrap();
        assert_eq!(load_capabilities(&file), None);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn opentherm_supported_platforms() {
        assert!(supported_platform("diamond3"));
        for name in ["diamond", "j49", "unknown", "thermostat-e"] {
            assert!(!supported_platform(name));
        }
    }

    #[test]
    fn active_diagnostics_decode_and_nulls_stay_null() {
        let (_, s) = parse(DIAG, &Schemas::known()).unwrap();
        assert_eq!(s.timestamp, T);
        assert_eq!(s.values["opentherm_ch_active"], json!(true));
        assert_eq!(s.values["opentherm_source_on"], json!(true));
        assert_eq!(s.values["opentherm_dhw_active"], json!(false));
        assert_eq!(s.values["opentherm_modulation"], json!(43));
        assert_eq!(s.values["opentherm_flow_temperature"], json!(50.5));
        assert_eq!(s.values["opentherm_dhw_temperature"], json!(50.5));
        assert_eq!(s.values["opentherm_return_temperature"], Value::Null);
        assert_eq!(s.values["opentherm_water_pressure"], Value::Null);
        assert_eq!(s.values["opentherm_oem_fault_code"], json!(0));
    }

    #[test]
    fn idle_and_requested_values_are_distinct() {
        let (_, s) = parse(IDLE, &Schemas::known()).unwrap();
        assert_eq!(s.values["opentherm_modulation"], json!(0));
        assert_eq!(s.values["opentherm_source_on"], json!(false));
        assert_eq!(s.values["opentherm_flow_temperature"], json!(65.4));
        let (diag, s) = parse(CONTROL, &Schemas::known()).unwrap();
        assert!(!diag);
        assert_eq!(s.timestamp, T);
        assert_eq!(s.values["opentherm_requested_flow_temperature"], json!(55));
    }

    #[test]
    fn old_records_do_not_overwrite_new_ones_and_expire() {
        let mut samples = Samples::new(true);
        samples.line(DIAG, T);
        samples.line(CONTROL, T);
        samples.line(&IDLE.replace("1767225600", "1767225599"), T);
        assert_eq!(samples.shown(T)["opentherm_modulation"], json!(43));
        let stale = samples.shown(T + MAX_AGE + 1);
        assert_eq!(stale["opentherm_modulation"], Value::Null);
        assert_eq!(stale["opentherm_source_on"], Value::Null);
        assert_eq!(stale[GRAPH_NUMBERS[0].0], Value::Null);
        assert_eq!(stale["opentherm_requested_flow_temperature"], Value::Null);
        assert_eq!(stale["opentherm_diagnostics_timestamp"], json!("2026-01-01T00:00:00Z"));
    }

    #[test]
    fn reader_handles_partial_lines_rotation_and_truncation() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!("nestlocal-opentherm-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("nlevent");
        let (part, last) = DIAG.rsplit_once(' ').unwrap();
        std::fs::write(&path, part).unwrap();
        let mut reader = Reader::open(&path).unwrap();
        let mut samples = Samples::new(true);
        reader.read(&mut samples, T).unwrap();
        assert!(samples.diagnostics.is_none());
        writeln!(std::fs::OpenOptions::new().append(true).open(&path).unwrap(), " {last}").unwrap();
        reader.read(&mut samples, T).unwrap();
        assert_eq!(samples.shown(T)["opentherm_modulation"], json!(43));
        std::fs::rename(&path, dir.join("nlevent#1")).unwrap();
        std::fs::write(&path, format!("{CONTROL}\n")).unwrap();
        assert!(!reader.current(&path));
        let mut reader = Reader::open(&path).unwrap();
        reader.read(&mut samples, T).unwrap();
        assert_eq!(samples.shown(T)["opentherm_requested_flow_temperature"], json!(55));
        std::fs::write(&path, b"").unwrap();
        assert!(!reader.current(&path));
        std::fs::remove_dir_all(dir).unwrap();
    }

    fn header(event: &str, fields: &[(&str, &str)]) -> String {
        let fields: Vec<_> = fields.iter().map(|(name, kind)| json!({"name":name,"type":[kind,"null"]})).collect();
        format!("2026-01-01T00:00:00 %{event} {}", json!({"fields":fields}))
    }

    #[test]
    fn opentherm_schema_reordered_extended_and_missing_fields() {
        let mut samples = Samples::new(false);
        samples.line(DIAG, T);
        assert!(samples.diagnostics.is_none()); // no guesses on unknown firmware
        samples.line(&header(DIAG_EVENT, &[
            ("BoilerReturnWaterInTemp", "decimal"), ("Extra", "string"),
            ("Timestamp", "integer"), ("BoilerSupplyWaterOutTemp", "decimal"),
            ("CentralHeatingWaterPressure", "decimal"), ("RelativeModulationLevel", "decimal"),
            ("SourceOn", "integer"), ("CentralHeatingActive", "integer"), ("HotWaterActive", "integer"),
        ]), T);
        samples.line("2026-01-01T00:00:00 RemoteModulatingBoilerDiag 39.2 \"new field with spaces\" 1767225600 50.5 1.5 43 1 1 0", T);
        let v = samples.shown(T);
        assert_eq!(v["opentherm_return_temperature"], json!(39.2));
        assert_eq!(v["opentherm_flow_temperature"], json!(50.5));
        assert_eq!(v["opentherm_water_pressure"], json!(1.5));
        assert_eq!(v["opentherm_modulation"], json!(43));
        assert_eq!(v["opentherm_source_on"], json!(true));
        assert_eq!(v["opentherm_fault"], Value::Null);
        assert_eq!(v[GRAPH_NUMBERS[0].0], json!(50.5));
        assert_eq!(samples.capabilities, RETURN | PRESSURE);
        samples.line(&header(CONTROL_EVENT, &[("ControllerName", "string"), ("BoilerSetPoint", "decimal")]), T);
        samples.line("2026-01-01T00:00:00 RethinkStateResults \"new controller\" 55", T);
        assert_eq!(samples.shown(T)["opentherm_requested_flow_temperature"], json!(55));
        samples.line("2026-01-01T00:00:00 RethinkStateResults \"unclosed 75", T);
        assert_eq!(samples.shown(T)["opentherm_requested_flow_temperature"], json!(55));
    }

    #[test]
    fn opentherm_schema_invalid_replacement_never_falls_back() {
        let mut samples = Samples::new(true);
        samples.line(DIAG, T);
        assert!(samples.diagnostics.is_some());
        samples.line("2026-01-01T00:00:00 %RemoteModulatingBoilerDiag {}", T);
        samples.line(DIAG, T);
        assert!(samples.diagnostics.is_none());
        samples.line(&header(DIAG_EVENT, &[("Timestamp","integer"),("Timestamp","integer")]), T);
        assert!(samples.schemas.diagnostics.is_none());
        samples.line(&header(DIAG_EVENT, &[("Timestamp","integer"),("RelativeModulationLevel","string")]), T);
        samples.line("2026-01-01T00:00:00 RemoteModulatingBoilerDiag 1767225600 50", T);
        assert_eq!(samples.shown(T)["opentherm_modulation"], Value::Null);
        samples.line(&header(DIAG_EVENT, &[("Timestamp","integer"),("RelativeModulationLevel","decimal")]), T);
        samples.line("2026-01-01T00:00:00 RemoteModulatingBoilerDiag 1767225600 50", T);
        assert_eq!(samples.shown(T)["opentherm_modulation"], json!(50));
    }

    #[test]
    fn opentherm_schema_survives_rotation_and_repeated_header() {
        let dir = std::env::temp_dir().join(format!("nestlocal-ot-schema-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("nlevent");
        let decl = header(DIAG_EVENT, &[("RelativeModulationLevel","decimal"),("Timestamp","integer")]);
        std::fs::write(&path, format!("{decl}\n2026-01-01T00:00:00 RemoteModulatingBoilerDiag 43 1767225600\n{decl}\n")).unwrap();
        let mut samples = Samples::new(false);
        Reader::open(&path).unwrap().read(&mut samples, T).unwrap();
        assert_eq!(samples.shown(T)["opentherm_modulation"], json!(43));
        std::fs::rename(&path, dir.join("old")).unwrap();
        std::fs::write(&path, "2026-01-01T00:00:01 RemoteModulatingBoilerDiag 44 1767225601\n").unwrap();
        Reader::open(&path).unwrap().read(&mut samples, T+1).unwrap();
        assert_eq!(samples.shown(T+1)["opentherm_modulation"], json!(44));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn opentherm_supply_readback_precedence() {
        let g = crate::opentherm_supply::Generation { pid: 12, start_ticks: 34 };
        let mut view = View::default();
        let mut saved = Fields::new();
        saved.insert("opentherm_max_supply_temperature".into(), json!(55));
        view.update(saved.clone(), None, true);
        view.native_supply = Some(NativeSupply { generation:g, timestamp:T, degrees:50 });
        assert_eq!(view.shown(Some(g), T)["opentherm_max_supply_temperature"], json!(50));
        assert_eq!(view.shown(None, T)["opentherm_max_supply_temperature"], json!(55));
        view.update(saved, Some(T+1), true);
        assert_eq!(view.shown(Some(g), T+1)["opentherm_max_supply_temperature"], json!(55));
        assert!(view.native_supply.is_none());
        let mut samples = Samples::new(true);
        samples.line("2026-01-01T00:00:00 BoilerSupplySetTemp 50.000", T);
        assert_eq!(samples.supply_maximum(T, Some(T-1), json!(55)), json!(50));
        assert_eq!(samples.supply_maximum(T, Some(T+1), json!(55)), json!(55));
    }

    #[test]
    fn schema_headers_and_truncated_records_are_ignored() {
        assert!(parse("2026-01-01T00:00:00 %RemoteModulatingBoilerDiag {}", &Schemas::known()).is_none());
        assert!(parse(DIAG.rsplit_once(' ').unwrap().0, &Schemas::known()).is_none());
        assert!(parse("2026-01-01T00:00:00 RethinkStateResults 21", &Schemas::known()).is_none());
        assert_eq!(flag("-"), Value::Null);
        assert_eq!(decimal("NaN"), Value::Null);
    }
}
