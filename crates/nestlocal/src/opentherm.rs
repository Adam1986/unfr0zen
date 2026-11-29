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
    ("opentherm_max_supply_temperature", "Maximum Supply Temperature", "°C", "temperature"),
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

// Only the Gen 3 platform and its event schema have been validated.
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
    registers: Mutex<Fields>,
    pilot_idle: Mutex<Option<i64>>,
    capabilities: AtomicU8,
    discovery_ready: AtomicBool,
    cleanup_done: AtomicBool,
}

impl Watch {
    pub fn shown(&self) -> Fields {
        let mut fields = empty_state();
        {
            let view = self.shown.lock().unwrap();
            let generation = view.native_supply.and_then(|_| crate::opentherm_supply::current_generation());
            fields.extend(view.shown(generation, chrono::Utc::now().timestamp()));
        }
        fields.extend(self.register_fields());
        fields
    }

    // Conservative control admission only; diagnostic samples are not a
    // real-time boiler interlock. The native heating-state guard remains.
    pub(crate) fn control_idle(&self, now: i64) -> bool {
        self.pilot_idle.lock().unwrap().is_some_and(|t| (0..=180).contains(&now.saturating_sub(t)))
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

    pub(crate) fn register_fields(&self) -> Fields {
        self.registers.lock().unwrap().clone()
    }

    pub(crate) fn update_registers(&self, next: Fields) -> bool {
        let mut old = self.registers.lock().unwrap();
        if *old == next { return false; }
        *old = next;
        true
    }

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
    diagnostics: Option<Sample>,
    control: Option<Sample>,
    supply_setting: Option<(i64, Value)>,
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

// Some stock 6.4-8 records omit one delimiter. Repair only the two
// observed shapes, at their documented positions, with the entire
// reconstructed record checked against the expected field types.
fn diagnostic_fields(mut f: Vec<&str>) -> Option<Vec<&str>> {
    if f.len() == 23 { return Some(f); }
    if f.len() != 22 { return None; }
    let flow = f[16].strip_prefix('-')?;
    let (whole, frac) = flow.split_once('.')?;
    if whole.is_empty() || !whole.bytes().all(|b| b.is_ascii_digit())
        || frac.len() != 6 || !frac.bytes().all(|b| b.is_ascii_digit())
        || !(0.0..=100.0).contains(&flow.parse::<f64>().ok()?) { return None; }
    f[16] = "-";
    f.insert(17, flow);
    let int = |v: &str| v == "-" || v.parse::<u32>().is_ok();
    let dec = |v: &str| v == "-" || v.parse::<f64>().is_ok_and(f64::is_finite);
    if f[0].parse::<i64>().is_err()
        || !f[1..14].iter().all(|v| matches!(*v, "0" | "1" | "-"))
        || !int(f[14]) || !f[15..21].iter().all(|v| dec(v))
        || !int(f[21]) || !int(f[22]) { return None; }
    Some(f)
}

fn control_fields(mut f: Vec<&str>) -> Option<Vec<&str>> {
    if f.len() == 19 { return Some(f); }
    if f.len() != 18 || f[7] != "0.000false" { return None; }
    f[7] = "0.000";
    f.insert(8, "false");
    let dec = |v: &str| v.parse::<f64>().is_ok_and(f64::is_finite);
    let boolean = |v: &str| matches!(v, "true" | "false");
    let int = |v: &str| v.parse::<i64>().is_ok();
    if !f[..8].iter().all(|v| dec(v))
        || !f[8..11].iter().all(|v| boolean(v))
        || !f[11..13].iter().all(|v| int(v))
        || !f[13..15].iter().all(|v| boolean(v))
        || !f[15..17].iter().all(|v| int(v))
        || !f[17].starts_with('"') || !f[17].ends_with('"')
        || !dec(f[18]) { return None; }
    Some(f)
}

fn parse(line: &str) -> Option<(bool, Sample)> {
    let mut words = line.split_whitespace();
    let logged = words.next()?;
    let event = words.next()?;
    match event {
        "RemoteModulatingBoilerDiag" => {
            // Do not silently shift positions if another firmware adds
            // fields, or accept arbitrary truncated records.
            let f = diagnostic_fields(words.collect())?;
            let t = f[0].parse::<i64>().ok()?;
            let mut values = Fields::new();
            for (key, i) in [("opentherm_fault", 1), ("opentherm_ch_active", 2),
                             ("opentherm_dhw_active", 3), ("opentherm_source_on", 4)] {
                values.insert(key.into(), flag(f[i]));
            }
            for (key, i) in [("opentherm_modulation", 15), ("opentherm_water_pressure", 16),
                             ("opentherm_flow_temperature", 17), ("opentherm_dhw_temperature", 18),
                             ("opentherm_return_temperature", 20)] {
                values.insert(key.into(), decimal(f[i]));
            }
            values.insert("opentherm_oem_fault_code".into(), code(f[14]));
            values.insert("opentherm_diagnostic_code".into(), code(f[21]));
            graph_values(&mut values);
            Some((true, Sample { timestamp: t, values }))
        }
        "RethinkStateResults" => {
            let f = control_fields(words.collect())?;
            let t = chrono::NaiveDateTime::parse_from_str(logged, "%Y-%m-%dT%H:%M:%S").ok()?.and_utc().timestamp();
            let mut values = Fields::new();
            values.insert("opentherm_requested_flow_temperature".into(), decimal(f[6]));
            Some((false, Sample { timestamp: t, values }))
        }
        _ => None,
    }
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
        let Some((diag, sample)) = parse(line) else { return; };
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

    fn shown(&self, now: i64, maximum: Value) -> Fields {
        let mut state = empty_state();
        state.insert("opentherm_max_supply_temperature".into(), maximum);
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

/// Runs only for MQTT. No wake locks, boiler commands or settings writes.
pub fn watch(state: Arc<Watch>, path: PathBuf, settings: PathBuf, changed: impl Fn() + Send + Sync + 'static) {
    let changed = Arc::new(changed);
    let notify = changed.clone();
    crate::ot_registers::watch(state.clone(), settings.clone(), move || notify());
    let cache = Path::new(CAPABILITIES_PATH);
    let mut saved_caps = load_capabilities(cache);
    if let Some(bits) = saved_caps { state.learn_capabilities(bits); }
    std::thread::spawn(move || {
        let mut reader: Option<Reader> = None;
        let mut samples = Samples::default();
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
                *state.pilot_idle.lock().unwrap() = samples.diagnostics.as_ref().and_then(|sample| {
                    if started.is_some_and(|start| sample.timestamp >= start && sample.timestamp <= now)
                        && FLAGS.iter().all(|(key, ..)| sample.values.get(*key).and_then(Value::as_bool) == Some(false)) {
                        Some(sample.timestamp)
                    } else { None }
                });
                let limit = samples.supply_maximum(now, started, maximum(&config));
                let event_at = samples.supply_setting.as_ref()
                    .filter(|(t, _)| started.is_some_and(|start| *t >= start && *t <= now))
                    .map(|(t, _)| *t);
                let updated = state.update(samples.shown(now, limit), event_at, true);
                if updated || capabilities_new || ready_new { changed(); }
            } else {
                reader = None;
                samples = Samples::default();
                *state.pilot_idle.lock().unwrap() = None;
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
                if state.update(empty_state(), None, false) || caps_changed { changed(); }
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
        let (_, s) = parse(DIAG).unwrap();
        assert_eq!(s.values[GRAPH_NUMBERS[0].0], json!(50.5));
        let (_, s) = parse(IDLE).unwrap();
        assert_eq!(s.values[GRAPH_NUMBERS[2].0], json!(65.4));
    }

    #[test]
    fn opentherm_capabilities_learn_only_valid_evidence_and_survive_missing_samples() {
        let mut samples = Samples::default();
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
        let (_, s) = parse(DIAG).unwrap();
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
        let (_, s) = parse(IDLE).unwrap();
        assert_eq!(s.values["opentherm_modulation"], json!(0));
        assert_eq!(s.values["opentherm_source_on"], json!(false));
        assert_eq!(s.values["opentherm_flow_temperature"], json!(65.4));
        let (diag, s) = parse(CONTROL).unwrap();
        assert!(!diag);
        assert_eq!(s.timestamp, T);
        assert_eq!(s.values["opentherm_requested_flow_temperature"], json!(55));
        assert_eq!(maximum(br#"<s key="supplytemp" value="3604480"/>"#), json!(55));
        assert_eq!(maximum(b"missing"), Value::Null);
    }

    #[test]
    fn old_records_do_not_overwrite_new_ones_and_expire() {
        let mut samples = Samples::default();
        samples.line(DIAG, T);
        samples.line(CONTROL, T);
        samples.line(&IDLE.replace("1767225600", "1767225599"), T);
        assert_eq!(samples.shown(T, json!(55))["opentherm_modulation"], json!(43));
        let stale = samples.shown(T + MAX_AGE + 1, json!(55));
        assert_eq!(stale["opentherm_modulation"], Value::Null);
        assert_eq!(stale["opentherm_source_on"], Value::Null);
        assert_eq!(stale[GRAPH_NUMBERS[0].0], Value::Null);
        assert_eq!(stale["opentherm_requested_flow_temperature"], Value::Null);
        assert_eq!(stale["opentherm_max_supply_temperature"], json!(55));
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
        let mut samples = Samples::default();
        reader.read(&mut samples, T).unwrap();
        assert!(samples.diagnostics.is_none());
        writeln!(std::fs::OpenOptions::new().append(true).open(&path).unwrap(), " {last}").unwrap();
        reader.read(&mut samples, T).unwrap();
        assert_eq!(samples.shown(T, Value::Null)["opentherm_modulation"], json!(43));
        std::fs::rename(&path, dir.join("nlevent#1")).unwrap();
        std::fs::write(&path, format!("{CONTROL}\n")).unwrap();
        assert!(!reader.current(&path));
        let mut reader = Reader::open(&path).unwrap();
        reader.read(&mut samples, T).unwrap();
        assert_eq!(samples.shown(T, Value::Null)["opentherm_requested_flow_temperature"], json!(55));
        std::fs::write(&path, b"").unwrap();
        assert!(!reader.current(&path));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn opentherm_native_ack_beats_older_log_and_settings_until_newer_event() {
        use crate::opentherm_supply::Generation;
        let generation = Generation {pid:42, start_ticks:123};
        let newer = Generation {start_ticks:124,..generation};
        let mut view = View::default();
        let value = |degrees: u32| std::iter::once(("opentherm_max_supply_temperature".into(), json!(degrees))).collect::<Fields>();
        let shown = |v: &View, g, now| v.shown(g,now)["opentherm_max_supply_temperature"].clone();
        view.update(value(65), Some(T), true);
        view.native_supply = Some(NativeSupply {generation,timestamp:T+10,degrees:55});
        assert_eq!(shown(&view,Some(generation),T+11),json!(55));
        view.update(value(65), Some(T), true);
        assert_eq!(shown(&view,Some(generation),T+60),json!(55));
        view.update(value(65), None, true);
        assert_eq!(shown(&view,Some(generation),T+60),json!(55));
        assert_eq!(shown(&view,Some(newer),T+60),json!(65));
        assert_eq!(shown(&view,None,T+60),json!(65));
        assert_eq!(shown(&view,Some(generation),T+9),json!(65));
        // A buffered setting event from the same second must not undo
        // the correlated native readback.
        view.update(value(65), Some(T+10), true);
        assert_eq!(shown(&view,Some(generation),T+60),json!(55));
        view.update(value(60), Some(T+61), true);
        assert_eq!(shown(&view,Some(generation),T+62),json!(60));
        assert!(view.native_supply.is_none());
        view.native_supply = Some(NativeSupply {generation,timestamp:T+63,degrees:55});
        view.update(empty_state(), None, false);
        assert!(view.native_supply.is_none());
    }

    #[test]
    fn supply_setting_uses_current_session_event_and_saved_fallback() {
        let mut samples = Samples::default();
        let saved = json!(55);
        assert_eq!(samples.supply_maximum(T, Some(T-60), saved.clone()), saved);
        samples.line("2026-01-01T00:00:00 BoilerSupplySetTemp 50.000", T);
        assert_eq!(samples.supply_maximum(T, Some(T-60), saved.clone()), json!(50));
        assert_eq!(samples.supply_maximum(T+7200, Some(T-60), saved.clone()), json!(50));
        assert_eq!(samples.supply_maximum(T+60, Some(T+30), saved.clone()), saved);
        assert_eq!(samples.supply_maximum(T, None, saved.clone()), saved);
        assert_eq!(samples.supply_maximum(T-1, Some(T-60), saved.clone()), saved);
        samples.line("2026-01-01T00:00:01 BoilerSupplySetTemp 55.000", T+1);
        assert_eq!(samples.supply_maximum(T+1, Some(T-60), json!(50)), json!(55));
        for bad in ["NaN", "0", "-1", "101", "50 extra"] {
            assert!(supply_setting_event(&format!("2026-01-01T00:00:00 BoilerSupplySetTemp {bad}")).is_none());
        }
        let stat = format!("123 (nlclient) S {} 12345", vec!["0";18].join(" "));
        assert_eq!(process_start(&stat, 1000, 100), Some(1124));
    }

    #[test]
    fn opentherm_observed_missing_delimiters_preserve_measurements() {
        let cases = [
            ("1795979864", "0", "47.199997", "40.300003", 47.2, 40.3),
            ("1795979923", "0", "48.500000", "40.300003", 48.5, 40.3),
            ("1795979981", "0", "49.300003", "39.899994", 49.3, 39.9),
            ("1795980076", "1", "68.199997", "47.199997", 68.2, 47.2),
            ("1795980134", "0", "63.899994", "58.500000", 63.9, 58.5),
        ];
        for (ts, dhw, flow, hot, flow_expected, hot_expected) in cases {
            let raw = format!("2026-11-29T19:22:14 RemoteModulatingBoilerDiag {ts} 0 0 {dhw} 0 0 0 0 0 0 0 0 0 0 0 0.000000 -{flow} {hot} - - - 0");
            let (diag, sample) = parse(&raw).unwrap();
            assert!(diag);
            assert_eq!(sample.timestamp, ts.parse::<i64>().unwrap());
            assert_eq!(sample.values["opentherm_water_pressure"], Value::Null);
            assert_eq!(sample.values["opentherm_flow_temperature"], json!(flow_expected));
            assert_eq!(sample.values["opentherm_dhw_temperature"], json!(hot_expected));
            assert_eq!(sample.values["opentherm_dhw_active"], json!(dhw == "1"));
            assert_eq!(sample.values[GRAPH_NUMBERS[if dhw == "1" {1} else {2}].0], json!(flow_expected));
            assert_eq!(capability_bits(&sample.values) & PRESSURE, 0);
            let normal = raw.replace(&format!("-{flow}"), &format!("- {flow}"));
            assert_eq!(parse(&normal), Some((true, sample)));
        }
        let control = "2026-11-29T17:24:26 RethinkStateResults 21.000 20.720 21.280 24.000 1000.000 -1.000 46.111 0.000false false false 0 0 true true 0 3 \"CARBON\" 20.910";
        let (diag, sample) = parse(control).unwrap();
        assert!(!diag);
        assert_eq!(sample.values["opentherm_requested_flow_temperature"], json!(46.11));
        assert_eq!(parse(&control.replace("0.000false", "0.000 false")), Some((false, sample)));
        assert!(parse(&control.replace("0.000false", "0.000garbage")).is_none());
        assert!(parse(&control.replace("true true", "true rubbish")).is_none());
        let merged = DIAG.replace("- 50.500000", "-50.500000");
        assert!(parse(&merged).is_some());
        assert!(parse(&merged.replace("-50.500000", "-150.500000")).is_none());
        assert!(parse(&merged.replace("-50.500000", "-50.5")).is_none());
        assert!(parse(&merged.replace("50.500000 - - - 0", "50.500000 - - - invalid")).is_none());
        assert!(parse(merged.rsplit_once(' ').unwrap().0).is_none());
    }

    #[test]
    fn schema_headers_and_truncated_records_are_ignored() {
        assert!(parse("2026-01-01T00:00:00 %RemoteModulatingBoilerDiag {}").is_none());
        assert!(parse(DIAG.rsplit_once(' ').unwrap().0).is_none());
        assert!(parse("2026-01-01T00:00:00 RethinkStateResults 21").is_none());
        assert_eq!(flag("-"), Value::Null);
        assert_eq!(decimal("NaN"), Value::Null);
    }
}
