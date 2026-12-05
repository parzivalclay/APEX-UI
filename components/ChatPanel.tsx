"use client";

import { useEffect, useRef, useState } from "react";
import { tr } from "@/lib/i18n";

type Msg = { role: "user" | "assistant"; content: string };

const ACCENT = "#00e5ff";

export default function ChatPanel() {
  const [open, setOpen] = useState(false);
  const [msgs, setMsgs] = useState<Msg[]>([{ role: "assistant", content: tr.welcome }]);
  const [input, setInput] = useState("");
  const [busy, setBusy] = useState(false);
  const endRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    endRef.current?.scrollIntoView({ behavior: "smooth" });
  }, [msgs, busy]);

  async function send() {
    const text = input.trim();
    if (!text || busy) return;
    const next: Msg[] = [...msgs, { role: "user", content: text }];
    setMsgs(next);
    setInput("");
    setBusy(true);
    try {
      const res = await fetch("/api/chat", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ messages: next }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error ?? tr.error);
      setMsgs([...next, { role: "assistant", content: data.reply }]);
    } catch (e) {
      setMsgs([...next, { role: "assistant", content: e instanceof Error ? e.message : tr.error }]);
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <button
        type="button"
        onClick={() => setOpen((o) => !o)}
        aria-expanded={open}
        style={{
          position: "fixed", right: 20, bottom: 20, zIndex: 50, padding: "10px 16px",
          background: "rgba(6,14,26,0.85)", border: `1px solid ${ACCENT}66`, borderRadius: 20,
          color: ACCENT, cursor: "pointer", fontSize: 12, letterSpacing: "0.08em",
        }}
      >
        {tr.chatOpen}
      </button>

      {open && (
        <div
          role="dialog"
          aria-label={tr.chatTitle}
          style={{
            position: "fixed", right: 20, bottom: 70, zIndex: 50, width: "min(380px, 92vw)", height: 480,
            display: "flex", flexDirection: "column", background: "rgba(4,3,12,0.94)",
            border: `1px solid ${ACCENT}44`, borderRadius: 14, overflow: "hidden", backdropFilter: "blur(20px)",
          }}
        >
          <div style={{ display: "flex", alignItems: "center", padding: "12px 14px", borderBottom: `1px solid ${ACCENT}22`, color: ACCENT, fontSize: 12, letterSpacing: "0.08em" }}>
            {tr.chatTitle}
            <button type="button" onClick={() => setOpen(false)} aria-label={tr.close} style={{ marginLeft: "auto", background: "none", border: "none", color: "rgba(255,255,255,0.5)", cursor: "pointer", fontSize: 16 }}>×</button>
          </div>

          <div style={{ flex: 1, overflowY: "auto", padding: 12, display: "flex", flexDirection: "column", gap: 8 }}>
            {msgs.map((m, i) => (
              <div key={i} style={{
                alignSelf: m.role === "user" ? "flex-end" : "flex-start", maxWidth: "85%", padding: "8px 11px",
                borderRadius: 10, fontSize: 13, lineHeight: 1.45, whiteSpace: "pre-wrap",
                background: m.role === "user" ? `${ACCENT}22` : "rgba(255,255,255,0.05)",
                color: "rgba(240,237,232,0.92)",
              }}>
                {m.content}
              </div>
            ))}
            {busy && <div style={{ fontSize: 12, color: "rgba(255,255,255,0.45)" }}>{tr.thinking}</div>}
            <div ref={endRef} />
          </div>

          <form onSubmit={(e) => { e.preventDefault(); send(); }} style={{ display: "flex", gap: 8, padding: 10, borderTop: `1px solid ${ACCENT}22` }}>
            <input
              value={input}
              onChange={(e) => setInput(e.target.value)}
              placeholder={tr.chatPlaceholder}
              aria-label={tr.chatPlaceholder}
              style={{ flex: 1, padding: "8px 10px", background: "rgba(255,255,255,0.05)", border: `1px solid ${ACCENT}33`, borderRadius: 8, color: "#f0ede8", fontSize: 13, outline: "none" }}
            />
            <button type="submit" disabled={busy || !input.trim()} style={{ padding: "8px 12px", background: `${ACCENT}22`, border: `1px solid ${ACCENT}66`, borderRadius: 8, color: ACCENT, cursor: "pointer", fontSize: 12 }}>
              {tr.send}
            </button>
          </form>
        </div>
      )}
    </>
  );
}
