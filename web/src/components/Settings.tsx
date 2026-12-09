// Settings, the one-click downloads, and the first-run setup screen.

import { useEffect, useMemo, useRef, useState } from "react";
import qrcode from "qrcode-generator";
import {
  AudioLines,
  Bell,
  Brain,
  Check,
  ChevronRight,
  Copy,
  Cpu,
  Download,
  Eye,
  FolderOpen,
  Globe,
  Link2,
  Monitor,
  Moon,
  Play,
  RotateCcw,
  Shield,
  SlidersHorizontal,
  Smartphone,
  Square,
  Sun,
  Trash2,
  User,
  Volume2,
} from "lucide-react";
import { api, install, installable, isRemote } from "../api";
import { speak, stopSpeaking } from "../audio/speak";
import { errorToast, toast, useStore } from "../store";
import type { ModelResolution, Part, Settings as SettingsType } from "../types";
import { usePhone } from "../phone";
import { DEVICE, IS_MAC, cx, timeAgo } from "../util";
import { MODES, modeNote } from "./Composer";
import { Logo } from "./Sidebar";
import { Modal, Progress, Segmented, Spinner, StatusDot, Toggle } from "./ui";

const patch = (body: Partial<SettingsType>) => api("PATCH", "/api/settings", body).catch(errorToast);

const PART_ICONS: Record<Part["id"], JSX.Element> = {
  engine: <Cpu size={18} />,
  small: <Brain size={18} />,
  omni: <Eye size={18} />,
  guardian: <Shield size={18} />,
  browser: <Globe size={18} />,
};

const TABS = [
  { id: "general", label: "General", icon: <User size={15} />, color: "#8e8e93", note: "Name, personality, appearance" },
  { id: "voice", label: "Voice", icon: <AudioLines size={15} />, color: "#ff375f", note: "How Liquid Agent sounds" },
  { id: "safety", label: "Safety", icon: <Shield size={15} />, color: "#34c759", note: "What Liquid Agent may do without asking" },
  { id: "downloads", label: "Downloads", icon: <Download size={15} />, color: "#0a84ff", note: "Models and helpers" },
  { id: "remote", label: "Remote", icon: <Smartphone size={15} />, color: "#ff9f0a", note: "Use Liquid Agent from your phone" },
  { id: "advanced", label: "Advanced", icon: <SlidersHorizontal size={15} />, color: "#5e5ce6", note: "Memory, steps, creativity" },
];

/**
 * Settings. On a computer, tabs down the side. On a phone it works like the
 * iPhone's Settings app: a list ("home") that opens each section as its own page.
 */
export function SettingsModal() {
  const tab = useStore((s) => s.settingsOpen);
  const settings = useStore((s) => s.settings);
  const phone = usePhone();
  const nav = useRef<HTMLElement>(null);
  const last = useRef(tab);
  // Pages slide in from the right going in, and from the left coming back.
  const direction = tab === "home" ? "back" : last.current === "home" ? "in" : "";
  useEffect(() => {
    last.current = tab;
  }, [tab]);
  if (!tab || !settings) return null;
  const close = () => useStore.setState({ settingsOpen: null });
  const open = (id: string) => useStore.setState({ settingsOpen: id });
  const current = tab === "home" && !phone ? "general" : tab;
  const section = TABS.find((t) => t.id === current);

  return (
    <Modal
      title={phone ? (section?.label ?? "Settings") : "Settings"}
      onClose={close}
      wide
      className="settings-sheet"
      back={phone && section ? { label: "Settings", onClick: () => open("home") } : undefined}
    >
      {phone && current === "home" ? (
        <SettingsHome key="home" settings={settings} open={open} direction={direction} />
      ) : (
        <div className={cx("settings", direction && `slide-${direction}`)} key={phone ? current : "settings"}>
          <nav className="settings-nav" ref={nav}>
            {TABS.map((t) => (
              <button key={t.id} className={cx("nav-row", current === t.id && "active")} onClick={() => open(t.id)}>
                {t.icon}
                <span>{t.label}</span>
              </button>
            ))}
          </nav>
          <div className="settings-body">
            {current === "general" && <General settings={settings} />}
            {current === "voice" && <Voice settings={settings} />}
            {current === "safety" && <Safety settings={settings} />}
            {current === "downloads" && <Downloads />}
            {current === "remote" && <RemoteControl />}
            {current === "advanced" && <Advanced settings={settings} />}
          </div>
        </div>
      )}
    </Modal>
  );
}

/** Phones: the first page of Settings, a list like the iPhone's. */
function SettingsHome({ settings, open, direction }: { settings: SettingsType; open: (id: string) => void; direction: string }) {
  const update = useStore((s) => s.update);
  const remote = useStore((s) => s.remote);
  const name = settings.userName || "You";
  const value: Record<string, string> = {
    safety: MODES.find((m) => m.value === settings.approvalMode)?.label ?? "",
    remote: isRemote ? "Connected" : remote?.enabled ? "On" : "Off",
  };
  return (
    <div className={cx("settings-home", direction && `slide-${direction}`)}>
      <button className="settings-me" onClick={() => open("general")}>
        <span className="avatar big">{name.slice(0, 1).toUpperCase()}</span>
        <span className="settings-me-text">
          <span className="settings-me-name">{name}</span>
          <span className="settings-me-note">Liquid Agent on your {DEVICE}</span>
        </span>
        <ChevronRight size={18} className="chev" />
      </button>
      <div className="cell-group">
        {TABS.map((t) => (
          <button key={t.id} className="cell link-cell" onClick={() => open(t.id)}>
            <span className="cell-icon" style={{ background: t.color }}>
              {t.icon}
            </span>
            <span className="cell-label">{t.label}</span>
            {value[t.id] && <span className="cell-value">{value[t.id]}</span>}
            <ChevronRight size={18} className="chev" />
          </button>
        ))}
      </div>
      {update && <p className="cell-foot">{update.build ? `Liquid Agent ${update.version}, build ${update.build}` : `Liquid Agent ${update.version}`}</p>}
    </div>
  );
}

function Row({ title, detail, children }: { title: string; detail?: string; children: React.ReactNode }) {
  return (
    <div className="setting">
      <div className="setting-text">
        <div className="setting-title">{title}</div>
        {detail && <div className="setting-detail">{detail}</div>}
      </div>
      <div className="setting-control">{children}</div>
    </div>
  );
}

/** A text box that saves when you leave it. */
function SavedInput({ value, onSave, placeholder, type = "text", width }: { value: string; onSave: (v: string) => void; placeholder?: string; type?: string; width?: number }) {
  const [text, setText] = useState(value);
  return (
    <input
      className="input"
      type={type}
      value={text}
      placeholder={placeholder}
      style={width ? { width } : undefined}
      onChange={(e) => setText(e.target.value)}
      onBlur={() => text !== value && onSave(text)}
      onKeyDown={(e) => e.key === "Enter" && (e.target as HTMLInputElement).blur()}
    />
  );
}

function General({ settings }: { settings: SettingsType }) {
  return (
    <>
      <h3>General</h3>
      <Row title="Your name" detail="Used to greet you.">
        <SavedInput value={settings.userName} placeholder="Your first name" onSave={(userName) => patch({ userName })} />
      </Row>
      <Row title="Personality" detail="How Liquid Agent talks to you.">
        <select className="input" value={settings.personality} onChange={(e) => patch({ personality: e.target.value as SettingsType["personality"] })}>
          <option value="friendly">Friendly</option>
          <option value="concise">Short and to the point</option>
          <option value="playful">Playful</option>
          <option value="professional">Professional</option>
        </select>
      </Row>
      <Row title="Appearance">
        <Segmented
          size="sm"
          value={settings.theme}
          onChange={(theme) => patch({ theme })}
          options={[
            { value: "system", label: "Auto", icon: <Monitor size={13} /> },
            { value: "light", label: "Light", icon: <Sun size={13} /> },
            { value: "dark", label: "Dark", icon: <Moon size={13} /> },
          ]}
        />
      </Row>
      <Row title="Home folder for files" detail="Where it reads and saves files when you don't give a full path.">
        <SavedInput value={settings.workspace} placeholder="~" onSave={(workspace) => patch({ workspace })} width={200} />
      </Row>
      <Row title="Notifications" detail="Tell me when an answer is ready or needs your OK while this tab is in the background.">
        <NotificationButton />
      </Row>
      <Updates settings={settings} />
    </>
  );
}

/** The version, and whether it keeps itself up to date. */
function Updates({ settings }: { settings: SettingsType }) {
  const update = useStore((s) => s.update);
  if (!update) return null;
  if (!update.managed)
    return (
      <Row
        title={`Version ${update.version}`}
        detail={update.build ? "It can't change its own folder, so run liquid-agent update to get the newest version." : "This copy runs from source. Update it with git pull."}
      >
        <span className="muted small">{update.build ? `Build ${update.build}` : "From source"}</span>
      </Row>
    );
  const working = update.state === "checking" || update.state === "downloading" || update.state === "updating";
  const status = {
    idle: update.checkedAt ? `Up to date. Checked ${timeAgo(update.checkedAt)}.` : settings.autoUpdate ? "Checks for a new version every few hours." : "Check for a new version whenever you like.",
    checking: "Checking for a new version…",
    downloading: `Downloading the new version… ${update.progress}%`,
    ready: settings.autoUpdate ? "A new version is ready. It goes in when nothing is running." : "A new version is ready.",
    updating: "Restarting with the new version…",
    error: update.error,
  }[update.state];
  return (
    <>
      <Row title="Update by itself" detail="Gets new versions in the background and switches over when nothing is running. Your chats and downloads stay.">
        <Toggle checked={settings.autoUpdate} onChange={(autoUpdate) => patch({ autoUpdate })} />
      </Row>
      <Row title={`Version ${update.version}, build ${update.build}`} detail={status}>
        {update.state === "ready" ? (
          <button className="btn primary" onClick={() => api("POST", "/api/update/apply").catch(errorToast)}>
            <Download size={14} /> Update now
          </button>
        ) : (
          <button className="btn" disabled={working} onClick={() => api("POST", "/api/update/check").catch(errorToast)}>
            {working ? <Spinner size={13} /> : <RotateCcw size={14} />} Check now
          </button>
        )}
      </Row>
    </>
  );
}

function NotificationButton() {
  const [state, setState] = useState(typeof Notification === "undefined" ? "unsupported" : Notification.permission);
  if (state === "granted")
    return (
      <span className="pill pill-accent">
        <Check size={12} /> On
      </span>
    );
  if (state === "unsupported" || state === "denied") return <span className="muted small">{state === "denied" ? "Blocked in your browser settings" : "Not available"}</span>;
  return (
    <button className="btn" onClick={() => Notification.requestPermission().then(setState)}>
      <Bell size={14} /> Turn on
    </button>
  );
}

function Voice({ settings }: { settings: SettingsType }) {
  const speaking = useStore((s) => s.speaking === "preview");
  return (
    <>
      <h3>Voice</h3>
      <p className="muted">Voice chat, dictation and reading aloud all use LFM3 Omni 2B on this {DEVICE}.</p>
      <Row title="Voice">
        <Segmented
          size="sm"
          value={settings.voice}
          onChange={(voice) => patch({ voice })}
          options={[
            { value: "female", label: "Voice A" },
            { value: "male", label: "Voice B" },
          ]}
        />
        <button className="btn" onClick={() => (speaking ? stopSpeaking() : speak("preview", `Hi! This is how I sound. I run right here on your ${DEVICE}.`))}>
          {speaking ? <Square size={12} fill="currentColor" /> : <Volume2 size={14} />} {speaking ? "Stop" : "Hear it"}
        </button>
      </Row>
      <Row title="Read answers aloud" detail="Speaks every new answer in text chats.">
        <Toggle checked={settings.speakReplies} onChange={(speakReplies) => patch({ speakReplies })} />
      </Row>
    </>
  );
}

function Safety({ settings }: { settings: SettingsType }) {
  const guardian = useStore((s) => s.parts.find((p) => p.id === "guardian"));
  const wanted = useStore((s) => s.guardianWanted);
  return (
    <>
      <h3>Safety</h3>
      <p className="muted">Choose how much Liquid Agent can do without asking. Reading things is always fine; changes to your {DEVICE} depend on this.</p>
      <div className="mode-cards">
        {MODES.map((m) => (
          <button key={m.value} className={cx("mode-card", settings.approvalMode === m.value && "selected")} onClick={() => patch({ approvalMode: m.value })}>
            <span className="mode-icon">{m.icon}</span>
            <span className="mode-title">{m.label}</span>
            <span className="mode-detail">{m.detail}</span>
            {m.value === "approveForMe" && modeNote(guardian, wanted) && <span className="mode-need">{modeNote(guardian, wanted)}</span>}
            {settings.approvalMode === m.value && <Check size={15} className="mode-check" />}
          </button>
        ))}
      </div>
      {guardian && (wanted || (settings.approvalMode === "approveForMe" && guardian.status !== "running")) && (
        <div className="parts">
          <PartRow part={guardian} />
        </div>
      )}
      {settings.approvalMode === "approveForMe" && guardian?.status !== "running" && !wanted && (
        <div className="notice">Auto 150M isn't running right now, so every action asks you until it's back.</div>
      )}
      <Row title="How careful Auto 150M is" detail={`Asks you when it's less than ${Math.round((1 - settings.guardianThreshold) * 100)}% sure an action is safe.`}>
        <input
          type="range"
          min={0.1}
          max={0.9}
          step={0.05}
          value={1 - settings.guardianThreshold}
          onChange={(e) => patch({ guardianThreshold: Math.round((1 - Number(e.target.value)) * 100) / 100 })}
        />
      </Row>
      <p className="muted small">Commands that could wipe data, like deleting everything or shutting down, always ask, in every mode.</p>
    </>
  );
}

export function PartRow({ part }: { part: Part }) {
  const busy = useStore((s) => s.busy);
  const act = (path: string, body?: unknown) => api("POST", path, body).catch(errorToast);
  const changing = busy || part.status === "installing" || part.status === "starting";
  const tone = part.status === "running" ? "ok" : part.status === "failed" ? "bad" : part.status === "installing" || part.status === "starting" ? "busy" : "off";
  const label = {
    missing: "Not downloaded",
    installing: part.text || "Downloading…",
    installed: "Downloaded",
    starting: "Starting…",
    running: "Ready",
    failed: part.error || "Something went wrong",
  }[part.status];
  const note = part.queued && part.status !== "installing" ? "Waiting its turn…" : part.live ? `${label} · the current size keeps working meanwhile` : label;

  return (
    <div className={cx("part", `status-${part.status}`)}>
      <span className="part-icon">{PART_ICONS[part.id]}</span>
      <div className="part-text">
        <div className="part-title">
          {part.title} <span className="muted small">· {part.size}</span>
        </div>
        <div className="part-detail">{part.detail}</div>
        {part.quants && (
          <label className="part-size">
            <span>Size</span>
            <select
              className="input"
              value={part.quant}
              disabled={changing}
              title={changing ? "Wait for the current download to finish" : undefined}
              onChange={(e) =>
                part.custom
                  ? api("POST", "/api/models/custom/quant", { file: e.target.value }).catch(errorToast)
                  : patch({ [`${part.id}Quant`]: e.target.value } as Partial<SettingsType>)
              }
            >
              {part.quants.map((q) => (
                <option key={q.id} value={q.id}>
                  {q.quant ? `${q.quant} · ` : ""}
                  {q.label} · {q.size}
                  {q.note ? ` · ${q.note}` : ""}
                  {q.onDisk ? " ✓" : ""}
                </option>
              ))}
            </select>
          </label>
        )}
        <div className={cx("part-status", part.status === "failed" && "bad")}>
          <StatusDot tone={part.queued ? "busy" : tone} /> {note}
        </div>
        {part.status === "installing" && <Progress value={part.fraction} />}
      </div>
      <div className="part-actions">
        {part.status === "missing" && !part.queued && (
          <button className="btn primary" onClick={() => act("/api/parts/install", { ids: part.id === "engine" ? ["engine"] : ["engine", part.id] })}>
            <Download size={14} /> Get
          </button>
        )}
        {part.status === "failed" && !part.queued && (
          <button className="btn primary" onClick={() => act("/api/parts/install", { ids: [part.id] })}>
            <RotateCcw size={14} /> Try again
          </button>
        )}
        {part.status === "installed" && part.id !== "engine" && (
          <button className="btn" onClick={() => act(`/api/parts/${part.id}/start`)}>
            <Play size={13} /> Start
          </button>
        )}
        {(part.status === "running" || part.status === "starting") && part.id !== "engine" && (
          <button className="btn" onClick={() => act(`/api/parts/${part.id}/stop`)}>
            <Square size={11} fill="currentColor" /> Stop
          </button>
        )}
        {part.status === "installing" && <button className="btn" onClick={() => act("/api/parts/cancel")}>Cancel</button>}
        {(part.status === "installed" || part.status === "running" || part.status === "failed") && !(part.id === "small" && part.custom) && (
          <button
            className="icon-btn"
            title="Remove download"
            aria-label="Remove download"
            onClick={() => confirm(`Remove ${part.title}? You can download it again later.`) && act(`/api/parts/${part.id}/remove`)}
          >
            <Trash2 size={14} />
          </button>
        )}
      </div>
    </div>
  );
}

function CustomModelModal({ part, onClose }: { part: Part; onClose: () => void }) {
  const [link, setLink] = useState(part.custom ? `https://huggingface.co/${part.custom.repo}` : "");
  const [result, setResult] = useState<ModelResolution | null>(null);
  const [selected, setSelected] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const find = async () => {
    if (!link.trim() || busy) return;
    setBusy(true);
    setError("");
    setResult(null);
    try {
      const found = await api<ModelResolution>("POST", "/api/models/resolve", { link: link.trim() });
      setResult(found);
      setSelected(found.requested ?? found.recommended);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const add = async () => {
    if (!result || !selected) return;
    setBusy(true);
    setError("");
    try {
      await api("POST", "/api/models/custom", { link: link.trim(), file: selected });
      toast("Downloading the model. It will start answering when it's ready.");
      onClose();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
      setBusy(false);
    }
  };

  return (
    <Modal
      title={part.custom ? "Change the Everyday brain" : "Add a model from Hugging Face"}
      onClose={onClose}
      wide
      footer={
        <>
          <button className="btn" onClick={onClose}>
            Cancel
          </button>
          <button className="btn primary" disabled={!result || !selected || busy} onClick={add}>
            <Download size={14} /> Use this model
          </button>
        </>
      }
    >
      <p className="muted">
        Paste a model link from huggingface.co. Liquid Agent finds its GGUF files, checks the header and runs it on this {DEVICE}. It replaces the built-in LFM3 1.7B for chat.
      </p>
      <div className="notice">A model you add hasn't been tested with Liquid Agent's tools. While it's answering, Full Auto works like Approve for Me: Auto 150M checks each action first.</div>
      <label className="field">
        <span>Hugging Face link</span>
        <input
          value={link}
          onChange={(e) => {
            setLink(e.target.value);
            setResult(null);
            setSelected("");
          }}
          onKeyDown={(e) => e.key === "Enter" && find()}
          placeholder="https://huggingface.co/org/model"
          autoFocus
        />
      </label>
      <div className="h3-row">
        <span className="muted small">Public models work right away. For a private or gated model, accept its terms and set HF_TOKEN before starting Liquid Agent.</span>
        <button className="btn" disabled={!link.trim() || busy} onClick={find}>
          {busy ? "Looking…" : "Find sizes"}
        </button>
      </div>
      {error && <div className="notice bad">{error}</div>}
      {result && (
        <>
          <Row title={result.label} detail={`${result.repo}${result.gated ? " · gated" : ""}`}>
            <a className="btn" href={result.licenseUrl ?? `https://huggingface.co/${result.repo}`} target="_blank" rel="noreferrer">
              {result.license ? `License: ${result.license}` : "Model page"}
            </a>
          </Row>
          <Row title="Size" detail="Recommended fits this computer's memory. Larger sizes answer better but take more space.">
            <select className="input" value={selected} onChange={(e) => setSelected(e.target.value)}>
              {result.variants.map((v) => (
                <option key={v.id} value={v.id}>
                  {v.label} · {v.quant} · {v.size}
                </option>
              ))}
            </select>
          </Row>
          {result.warning && <div className="notice">{result.warning}</div>}
        </>
      )}
    </Modal>
  );
}

function Downloads() {
  const parts = useStore((s) => s.parts);
  const busy = useStore((s) => s.busy);
  const missing = parts.filter((p) => p.status === "missing" || p.status === "failed").map((p) => p.id);
  return (
    <>
      <div className="h3-row downloads-head">
        <h3>Downloads</h3>
        {missing.length > 0 && (
          <button className="btn primary" disabled={busy} onClick={() => api("POST", "/api/parts/install", { ids: ["engine", ...missing.filter((id) => id !== "engine")] }).catch(errorToast)}>
            <Download size={14} /> Get everything
          </button>
        )}
      </div>
      <p className="muted">Everything runs on this {DEVICE}. Liquid Agent picks the right model for each message by itself.</p>
      <div className="parts">
        {parts.map((p) => (
          <PartRow key={p.id} part={p} />
        ))}
      </div>
      {!isRemote && (
        <button className="btn" onClick={() => api("POST", "/api/reveal").catch(errorToast)}>
          <FolderOpen size={14} /> {IS_MAC ? "Show files in Finder" : "Show files"}
        </button>
      )}
    </>
  );
}

/** A QR code of the pairing link, drawn as one SVG path. */
function QR({ text }: { text: string }) {
  const d = useMemo(() => {
    const qr = qrcode(0, "M");
    qr.addData(text);
    qr.make();
    const n = qr.getModuleCount();
    let path = "";
    for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (qr.isDark(r, c)) path += `M${c + 2} ${r + 2}h1v1h-1z`;
    return { path, size: n + 4 };
  }, [text]);
  return (
    <svg className="remote-qr" viewBox={`0 0 ${d.size} ${d.size}`} shapeRendering="crispEdges" role="img" aria-label="QR code of the remote control link">
      <rect width={d.size} height={d.size} fill="#fff" />
      <path d={d.path} fill="#000" />
    </svg>
  );
}

/** Remotely: put Liquid Agent on the Home Screen (iPhone, iPad) or install it (Chrome, Edge, Android). */
function InstallApp() {
  const [how, setHow] = useState(installable);
  if (how === "standalone")
    return (
      <Row title="Liquid Agent app" detail="Installed. Liquid Agent opens full screen from your Home Screen or app list.">
        <Check size={16} />
      </Row>
    );
  const go = () =>
    install().then((r) => {
      if (r === "accepted") toast("Liquid Agent is installed.");
      setHow(installable());
    }, errorToast);
  const detail =
    how === "ios"
      ? "Add Liquid Agent to your Home Screen to open it full screen, like an app."
      : how === "prompt"
        ? "Install Liquid Agent to open it in its own window, like an app."
        : "To use Liquid Agent like an app, choose Install app or Add to Home Screen in your browser's menu.";
  return (
    <Row title="Liquid Agent app" detail={detail}>
      {how && (
        <button className="btn primary" onClick={go}>
          <Smartphone size={14} /> {how === "ios" ? "Add to Home Screen" : "Install"}
        </button>
      )}
    </Row>
  );
}

/** Remote control from liquid-rc.mincoffical.codes: the switch, the pairing link and its QR code. */
function RemoteControl() {
  const remote = useStore((s) => s.remote);
  if (isRemote)
    return (
      <>
        <h3>Remote</h3>
        <InstallApp />
        <p className="muted">You're controlling Liquid Agent remotely. Everything is end-to-end encrypted between this device and your {DEVICE}.</p>
        <p className="muted">To turn remote control off or make a new link, use Settings → Remote on the {DEVICE} itself.</p>
      </>
    );
  if (!remote) return null;
  const set = (enabled: boolean) => api("POST", "/api/remote", { enabled }).catch(errorToast);
  const status = { off: "Off.", connecting: "Connecting to the relay…", online: remote.devices ? `On. ${remote.devices} device${remote.devices === 1 ? "" : "s"} connected.` : "On. Waiting for a device." }[remote.status];
  return (
    <>
      <h3>Remote</h3>
      <Row title="Remote control" detail={`Use Liquid Agent from your phone or any browser at liquid-rc.mincoffical.codes, while this ${DEVICE} is on and Liquid Agent is open.`}>
        <Toggle checked={remote.enabled} onChange={set} />
      </Row>
      {remote.enabled && (
        <>
          <Row title="Status" detail={status}>
            <StatusDot tone={remote.status === "online" ? "ok" : "busy"} />
          </Row>
          <div className="remote-pair">
            <QR text={remote.link} />
            <div className="remote-pair-copy">
              <h4>Pair a device</h4>
              <p className="muted">Scan the code with your phone's camera, or open the link in any browser. Anyone with the link can use Liquid Agent, so keep it to yourself.</p>
              <div className="remote-actions">
                <button
                  className="btn primary"
                  onClick={() => navigator.clipboard.writeText(remote.link).then(() => toast("Link copied."), errorToast)}
                >
                  <Copy size={14} /> Copy link
                </button>
                <button
                  className="btn"
                  onClick={() => {
                    if (confirm("Make a new link? Devices paired with the old one stop working.")) api("POST", "/api/remote/reset").catch(errorToast);
                  }}
                >
                  <RotateCcw size={14} /> New link
                </button>
              </div>
            </div>
          </div>
          <p className="muted small">The link holds an encryption key that never reaches the relay, so the relay only passes along scrambled data.</p>
        </>
      )}
    </>
  );
}

/** Swaps the Everyday brain for a GGUF model from Hugging Face. Lives in Advanced, away from Downloads and first-run setup. */
function EverydayModel() {
  const part = useStore((s) => s.parts.find((p) => p.id === "small"));
  const busy = useStore((s) => s.busy);
  const [open, setOpen] = useState(false);
  if (!part) return null;
  const custom = part.custom;
  const changing = busy || part.status === "installing" || part.status === "starting";
  const useBuiltIn = () => {
    if (!confirm(`Stop using ${custom?.label ?? "this model"}? Its download will be removed and the built-in LFM3 1.7B will be used.`)) return;
    api("DELETE", "/api/models/custom").catch(errorToast);
  };
  return (
    <>
      <Row
        title="Everyday brain model"
        detail={
          custom
            ? `${custom.label} · huggingface.co/${custom.repo}${custom.license ? ` · ${custom.license}` : ""}`
            : "The built-in LFM3 1.7B. You can run a GGUF model from Hugging Face instead."
        }
      >
        <button className="btn" disabled={changing} onClick={() => setOpen(true)}>
          <Link2 size={13} /> {custom ? "Change" : "Use a model from Hugging Face"}
        </button>
        {custom && (
          <button className="btn" disabled={changing} onClick={useBuiltIn}>
            Use built-in
          </button>
        )}
      </Row>
      {open && <CustomModelModal part={part} onClose={() => setOpen(false)} />}
    </>
  );
}

function Advanced({ settings }: { settings: SettingsType }) {
  const num = (key: keyof SettingsType, min: number, max: number) => (v: string) => {
    const n = Number(v);
    if (!Number.isFinite(n) || n < min || n > max) return toast(`Pick a number from ${min} to ${max}.`, "error");
    patch({ [key]: n } as Partial<SettingsType>);
  };
  return (
    <>
      <h3>Advanced</h3>
      <EverydayModel />
      <Row title="Memory for each chat" detail="How many tokens of the conversation go to the model. Smaller is faster.">
        <SavedInput type="number" width={110} value={String(settings.contextBudget)} onSave={num("contextBudget", 1000, 14000)} />
      </Row>
      <Row title="Tool output kept" detail="Characters of each tool result the model sees.">
        <SavedInput type="number" width={110} value={String(settings.toolOutputLimit)} onSave={num("toolOutputLimit", 500, 20000)} />
      </Row>
      <Row title="Most steps per answer">
        <SavedInput type="number" width={110} value={String(settings.maxSteps)} onSave={num("maxSteps", 1, 20)} />
      </Row>
      <Row title="Creativity" detail={`Temperature ${settings.temperature.toFixed(2)} for the everyday brain.`}>
        <input type="range" min={0} max={1} step={0.05} value={settings.temperature} onChange={(e) => patch({ temperature: Number(e.target.value) })} />
      </Row>
      <Row title="Delete all chats" detail="Removes every conversation and the files you added. Memory stays.">
        <button className="btn danger-text" onClick={() => confirm("Delete every chat? This can't be undone.") && api("DELETE", "/api/chats").then(() => (location.hash = "#/"), errorToast)}>
          <Trash2 size={14} /> Delete all
        </button>
      </Row>
    </>
  );
}

// ---- First run ----

const SIZES = [
  { id: "small", label: "Smaller", detail: "Fastest, least space", small: "QAD-Q4_0", omni: "Q4_0" },
  { id: "balanced", label: "Balanced", detail: "Good answers, quick", small: "Q4_K_M", omni: "Q4_K_M" },
  { id: "best", label: "Best", detail: "Best answers, needs more memory", small: "Q8_0", omni: "Q8_0" },
] as const;
type SizeId = (typeof SIZES)[number]["id"];

const PLANS = {
  all: ["engine", "small", "omni", "guardian", "browser"],
  text: ["engine", "small"],
} as const;

const gbText = (bytes: number) => `${(bytes / 1e9).toFixed(1)} GB`;

/** Bytes a plan downloads with a given size, from what the server says each part weighs. */
function planBytes(parts: Part[], ids: readonly Part["id"][], size: (typeof SIZES)[number]) {
  return ids.reduce((sum, id) => {
    const p = parts.find((x) => x.id === id);
    if (!p || p.status === "installed" || p.status === "running") return sum;
    if (!p.quants) return sum + p.bytes;
    const current = p.quants.find((q) => q.id === p.quant);
    const chosen = p.quants.find((q) => q.id === (id === "small" ? size.small : size.omni));
    // Omni's bytes include its audio and vision projector on top of the weights.
    return sum + (chosen?.bytes ?? 0) + (p.bytes - (current?.bytes ?? 0));
  }, 0);
}

export function Setup() {
  const { parts, busy, settings, machine } = useStore();
  const memoryGB = machine.memoryGB;
  const suggested: SizeId = memoryGB >= 16 ? "best" : memoryGB > 0 && memoryGB < 8 ? "small" : "balanced";
  const [plan, setPlan] = useState<keyof typeof PLANS>("all");
  const [sizeId, setSizeId] = useState<SizeId>(suggested);
  const [name, setName] = useState(settings?.userName ?? "");
  const size = SIZES.find((x) => x.id === sizeId)!;
  const installing = busy || parts.some((p) => p.status === "installing");
  const failed = parts.filter((p) => p.status === "failed");
  // A helper that failed to start (say its port is taken) mustn't hide the welcome screen:
  // retrying it alone would never get the brain, so setup could never finish.
  const stuck = failed.some((p) => ["engine", "small", "omni"].includes(p.id));

  const go = async () => {
    try {
      await api("PATCH", "/api/settings", { userName: name.trim(), smallQuant: size.small, omniQuant: size.omni });
      await api("POST", "/api/parts/install", { ids: PLANS[plan] });
      // Approve for Me turns itself on once Auto 150M is ready.
      if (plan === "all") await api("PATCH", "/api/settings", { approvalMode: "approveForMe" });
    } catch (e) {
      errorToast(e);
    }
  };

  if (installing || stuck) {
    const shown = parts.filter((p) => p.status !== "missing" || p.queued);
    const total = shown.reduce((sum, p) => sum + p.bytes, 0);
    const done = shown.reduce(
      (sum, p) => sum + (p.status === "installing" ? (p.fraction ?? 0) * p.bytes : ["installed", "starting", "running"].includes(p.status) ? p.bytes : 0),
      0,
    );
    const current = shown.find((p) => p.status === "installing");
    return (
      <div className="setup">
        <div className="setup-card">
          <Logo size={44} />
          <h1>{installing ? "Setting things up" : "Almost there"}</h1>
          {installing ? (
            <>
              <p className="muted">
                {current ? `Getting ${current.title.toLowerCase()}. ` : ""}
                You can leave this open and come back. Chat opens as soon as the first model is ready.
              </p>
              <div className="setup-progress">
                <Progress value={total ? done / total : undefined} />
                <span className="muted small">
                  {gbText(done)} of {gbText(total)}
                </span>
              </div>
            </>
          ) : (
            <p className="muted">Something didn't download. Check your internet and try again.</p>
          )}
          <div className="parts compact">
            {shown.map((p) => (
              <PartRow key={p.id} part={p} />
            ))}
          </div>
          {installing ? (
            <button className="btn" onClick={() => api("POST", "/api/parts/cancel").catch(errorToast)}>
              Pause
            </button>
          ) : (
            <button className="btn primary big" onClick={() => api("POST", "/api/parts/install", { ids: failed.map((p) => p.id) }).catch(errorToast)}>
              <RotateCcw size={16} /> Try again
            </button>
          )}
        </div>
      </div>
    );
  }

  return (
    <div className="setup">
      <div className="setup-card">
        <Logo size={52} />
        <h1>Welcome to Liquid Agent</h1>
        <p className="muted">A private assistant that lives on your {DEVICE}. Download it once and it works offline. Nothing you say leaves this computer.</p>
        <label className="field">
          <span>What should I call you?</span>
          <input value={name} onChange={(e) => setName(e.target.value)} placeholder="Your first name (optional)" />
        </label>
        <div className="plan-cards">
          <button className={cx("plan-card", plan === "all" && "selected")} onClick={() => setPlan("all")}>
            <span className="plan-head">
              <strong>Everything</strong>
              <span className="pill pill-accent">Recommended</span>
            </span>
            <span className="plan-size">About {gbText(planBytes(parts, PLANS.all, size))}</span>
            <ul>
              <li>Chat, writing and actions on your {DEVICE}</li>
              <li>Voice chat, pictures and your screen</li>
              <li>Auto 150M, which approves safe actions for you</li>
              <li>Clicks around websites for you</li>
            </ul>
          </button>
          <button className={cx("plan-card", plan === "text" && "selected")} onClick={() => setPlan("text")}>
            <span className="plan-head">
              <strong>Just chat</strong>
            </span>
            <span className="plan-size">About {gbText(planBytes(parts, PLANS.text, size))}</span>
            <ul>
              <li>Chat, writing and actions on your {DEVICE}</li>
              <li>Add voice and the rest later in Settings</li>
            </ul>
          </button>
        </div>
        <div className="size-pick">
          <div className="size-pick-head">
            <span>Model size</span>
            {memoryGB > 0 && <span className="muted small">This {DEVICE} has {memoryGB} GB of memory</span>}
          </div>
          <div className="size-options">
            {SIZES.map((x) => (
              <button key={x.id} className={cx("size-option", sizeId === x.id && "selected")} onClick={() => setSizeId(x.id)}>
                <span className="size-label">
                  {x.label}
                  {x.id === suggested && <span className="pill pill-accent">For this {DEVICE}</span>}
                </span>
                <span className="size-detail">{x.detail}</span>
              </button>
            ))}
          </div>
          <span className="muted small">You can change this later in Settings → Downloads.</span>
        </div>
        <button className="btn primary big wide" onClick={go}>
          <Download size={17} /> Download and set up
        </button>
        <p className="muted small">Downloads come from Hugging Face, GitHub and the Python and npm package sites. After that, no internet is needed except for web searches.</p>
      </div>
    </div>
  );
}
