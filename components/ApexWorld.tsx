"use client";

/**
 * ApexWorld - the Apex app's CURRENT main screen, replicated for the site.
 * Layers: app-blue backdrop → clickable orb core (ring + particles, same tap
 * cycle) → ReasoningWeb (verbatim copy from the app: circuit traces, orbit
 * rings, the full asymmetric roster, ambient motes) → OrbStatusBar (equalizer
 * + STANDBY cluster at the bottom).
 * Clicking any node opens the site's AGENT OVERVIEW window template; the
 * orb's tap cycle drives the whole web (standby → processing → speaking).
 */

import { useEffect, useRef, useState } from "react";
import ApexHeroOrb, { type OrbState } from "./ApexHeroOrb";
import ReasoningWebJs from "./ReasoningWeb";
import ShaderBackgroundJs from "./ShaderBackground";
import OrbStatusBar from "./OrbStatusBar";

export type NodeSel = { name: string; key: string; color: string };

// the copied .jsx defaults onSelect to null, which TS infers as `null | undefined`
const ReasoningWeb = ReasoningWebJs as unknown as React.ComponentType<{
  state?: string; trace?: unknown; mode?: string; coreless?: boolean;
  onSelect?: (n: NodeSel) => void; light?: boolean;
}>;
const ShaderBackground = ShaderBackgroundJs as unknown as React.ComponentType<{
  opacity?: number; voiceActive?: boolean; gold?: boolean;
}>;
type AgentInfo = {
  role: string;
  caps: string[];
  asks?: string[];
  status: "online" | "standby" | "integration";
};

/* Mirrors the ROSTER in ReasoningWeb.jsx (a verbatim copy from the Apex app, so
   it is not edited here). Backs the visually-hidden agent list that gives the
   decorative SVG graph a keyboard and screen-reader equivalent - keep in sync if
   the copy's roster changes. Names are Turkish for the visible/accessible labels. */
export const ROSTER: { key: string; name: string; color: string }[] = [
  { key: "chief_of_staff", name: "Baş danışman",   color: "#00e5ff" },
  { key: "memory",         name: "Hafıza",          color: "#00e5ff" },
  { key: "strategist",     name: "Stratejist",      color: "#00e5ff" },
  { key: "researcher",     name: "Araştırmacı",     color: "#00e5ff" },
  { key: "finance",        name: "Finans",          color: "#00e5ff" },
  { key: "editor",         name: "Editör",          color: "#00e5ff" },
  { key: "sales",          name: "Satış",           color: "#f5a623" },
  { key: "marketing",      name: "Pazarlama",       color: "#f5a623" },
  { key: "ops",            name: "Operasyon",       color: "#f5a623" },
  { key: "social_media",   name: "Sosyal medya",    color: "#f5a623" },
  { key: "engineering",    name: "Mühendislik",     color: "#f5a623" },
  { key: "design",         name: "Tasarım",         color: "#f5a623" },
  { key: "developer",      name: "Geliştirici",     color: "#f5a623" },
  { key: "analytics",      name: "Analitik",        color: "#7f9bb3" },
  { key: "crm",            name: "CRM",             color: "#7f9bb3" },
  { key: "calendar",       name: "Takvim",          color: "#7f9bb3" },
  { key: "email",          name: "E-posta",         color: "#7f9bb3" },
  { key: "drive",          name: "Drive",           color: "#7f9bb3" },
];

/* Overview data per ReasoningWeb roster id - the site's template content */
export const INFO: Record<string, AgentInfo> = {
  chief_of_staff: { role: "Sağ kol - günü yönetir", status: "online",
    caps: ["Günü önceliklendirir ve açık işleri kapatır", "Her isteği doğru uzmana yönlendirir", "Yalnızca gerçekten insan gerektiren işleri yükseltir"],
    asks: ["Bugün neye dikkat etmeliyim?", "Açık teklifleri takip et"] },
  memory: { role: "Uzun vadeli hafıza", status: "online",
    caps: ["Her müşteriyi, projeyi ve kararı hatırlar", "Her göreve bağlamı otomatik olarak besler", "Zamanla tercihleri öğrenir"],
    asks: ["X hakkında ne karar verdik?", "Bu müşteriyle geçmiş"] },
  strategist: { role: "Büyük resim düşüncesi", status: "online",
    caps: ["Haftalık strateji değerlendirmeleri", "Hedef ve kilometre taşı takibi", "Fırsat ve riskleri erken fark eder"],
    asks: ["Nereye daha çok yatırım yapmalıyız?"] },
  researcher: { role: "Derin araştırma", status: "online",
    caps: ["Pazar ve rakip araştırması", "Teknik derinlemesine incelemeler", "Kaynakları doğrulanmış özetler"],
    asks: ["Bu pazarı araştır", "Bu tedarikçileri karşılaştır"] },
  finance: { role: "Para takibi", status: "online",
    caps: ["Gelir ve satış hattı takibi", "Fiyatlandırma doğrulamaları", "Aylık performans özetleri"],
    asks: ["Bu ay nasıl geçti?", "Bu teklifin fiyatı doğru mu?"] },
  editor: { role: "Kalite kapısı", status: "online",
    caps: ["Her taslağı yeniden yazar ve sadeleştirir", "Marka sesini tutarlı tutar", "Yayına çıkmadan son kontrol"],
    asks: ["Bu gönderiyi cilala", "Bu e-postayı kısalt"] },
  sales: { role: "Anlaşma kapatıcı", status: "online",
    caps: ["Her potansiyel müşteri için takip mesajları", "Sıcak ulaşım taslakları", "Satış hattı hatırlatmaları, hiçbir şey soğumasın"],
    asks: ["Bir takip mesajı taslağı hazırla", "Kim sessizleşti?"] },
  marketing: { role: "Büyüme motoru", status: "online",
    caps: ["Kampanya üretimi", "Fiyat analizi", "Marka konumlandırma ve içerik takvimi"],
    asks: ["Kampanya oluştur", "Rakip araştırması"] },
  ops: { role: "İş operatörü", status: "online",
    caps: ["Müşteri teklifleri ve öneriler", "Proje kapsamı ve zaman çizelgeleri", "Tedarikçi bulma"],
    asks: ["Müşteri teklifi taslağı hazırla", "Proje kapsamını oluştur"] },
  social_media: { role: "Markanın sesi", status: "online",
    caps: ["Gönderi ve açıklama yazımı", "Reels senaryoları oluşturma", "Instagram, LinkedIn ve Facebook'a paylaşım"],
    asks: ["Gönderi açıklaması yaz", "Haftanın içeriğini planla"] },
  engineering: { role: "Mühendislik beyni", status: "online",
    caps: ["3D baskı ayarları ve malzemeler", "Toleranslar ve geçme", "Lazer gücü ve hız önerileri"],
    asks: ["STL dosyasını incele", "Toleransları hesapla"] },
  design: { role: "Görsel atölye", status: "online",
    caps: ["Arka plan kaldırma ve değiştirme", "Metin katmanları", "Sosyal medya için yeniden boyutlandırma", "Filtre ve iyileştirme"],
    asks: ["Arka planı kaldır", "Instagram için boyutlandır"] },
  developer: { role: "Yapım günlüğünün koruyucusu", status: "standby",
    caps: ["Apex'in geliştirme günlüğünü tutar", "Gün / hafta / ay bazında neyin yayınlandığını özetler", "Gelecek: Apex'in kendisini inşa eder"],
    asks: ["Geçen haftayı özetle"] },
  analytics: { role: "Sayı akışı", status: "integration",
    caps: ["Her kanalda performans metrikleri", "Haftalık değerlendirmeleri besler"] },
  crm: { role: "Müşteri hafıza bankası", status: "integration",
    caps: ["Her potansiyel müşteri ve müşteri tek bir hatta", "İlk temastan ödemeye kadar aşama takibi"] },
  calendar: { role: "Zaman planlama", status: "integration",
    caps: ["Takvimi bilir", "Hatırlatmalar ve takip zamanlaması"] },
  email: { role: "Gelen kutusu eli", status: "integration",
    caps: ["Gelen kutusu ayıklama ve yanıt taslakları", "Bağlı ve kullanımda"] },
  drive: { role: "Dosya erişimi", status: "integration",
    caps: ["Belgeleri okur ve düzenler", "Bağlı ve kullanımda"] },
};

const STATUS_LINE: Record<AgentInfo["status"], { color: string; text: string }> = {
  online: { color: "#34d399", text: "Çevrimiçi - Apex işleri otomatik olarak buna yönlendirir" },
  standby: { color: "#c9a84c", text: "Beklemede - aktif geliştirme aşamasında" },
  integration: { color: "#7f9bb3", text: "Entegrasyon - çekirdeğe bağlı" },
};

/* ── AGENT OVERVIEW window - the site's template (the app opens live cockpits) ── */
export function AgentOverview({ sel, onClose }: { sel: NodeSel; onClose: () => void }) {
  const [pos, setPos] = useState<{ x: number; y: number } | null>(null);
  const dragRef = useRef<{ sx: number; sy: number } | null>(null);
  const info = INFO[sel.key] ?? { role: "Uzman", status: "online" as const, caps: ["Apex çekirdeğinin bir parçası"] };
  const c = sel.color;
  const status = STATUS_LINE[info.status];

  useEffect(() => {
    setPos({ x: Math.max(8, window.innerWidth / 2 - 170), y: Math.max(90, window.innerHeight * 0.16) });
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") onClose(); };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  // Move focus into the window when it opens and hand it back on close, so the
  // keyboard does not stay stranded on the agent list behind it.
  const panelRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!pos) return;
    const opener = document.activeElement as HTMLElement | null;
    panelRef.current?.querySelector<HTMLElement>("button")?.focus();
    return () => { if (opener && document.contains(opener)) opener.focus(); };
  }, [pos]);

  const onMouseDown = (e: React.MouseEvent) => {
    if (!pos) return;
    dragRef.current = { sx: e.clientX - pos.x, sy: e.clientY - pos.y };
    const move = (ev: MouseEvent) => {
      if (dragRef.current) setPos({ x: ev.clientX - dragRef.current.sx, y: ev.clientY - dragRef.current.sy });
    };
    const up = () => {
      dragRef.current = null;
      document.removeEventListener("mousemove", move);
      document.removeEventListener("mouseup", up);
    };
    document.addEventListener("mousemove", move);
    document.addEventListener("mouseup", up);
  };

  if (!pos) return null;
  return (
    <div ref={panelRef} role="dialog" aria-modal="true" aria-label={`${sel.name} genel bakış`} style={{
      position: "fixed", left: pos.x, top: pos.y,
      width: "min(340px, 92vw)", zIndex: 60,
      background: "rgba(4,3,12,0.92)",
      backdropFilter: "blur(24px)",
      border: `1px solid ${c}44`,
      borderRadius: 16,
      boxShadow: `0 0 40px ${c}18, 0 8px 32px rgba(0,0,0,0.6)`,
      overflow: "hidden",
    }}>
      {/* header - drag handle */}
      <div onMouseDown={onMouseDown} style={{
        display: "flex", alignItems: "center", gap: 10, padding: "14px 16px",
        borderBottom: `1px solid ${c}22`, cursor: "grab", userSelect: "none",
        background: `linear-gradient(135deg, ${c}0a 0%, transparent 100%)`,
      }}>
        <div style={{
          width: 36, height: 36, borderRadius: "50%", background: `${c}14`,
          border: `1px solid ${c}44`, display: "flex", alignItems: "center", justifyContent: "center", flexShrink: 0,
        }}>
          <span style={{ width: 10, height: 10, borderRadius: "50%", background: c, boxShadow: `0 0 10px ${c}` }} />
        </div>
        <div>
          <div style={{ fontSize: 13, fontWeight: 600, letterSpacing: "0.08em", color: c }}>{sel.name.toLocaleUpperCase("tr-TR")}</div>
          <div style={{ fontSize: 10, color: "rgba(255,255,255,0.35)", letterSpacing: "0.06em", textTransform: "uppercase" }}>{info.role}</div>
        </div>
        <button onClick={onClose} aria-label="Kapat"
          style={{ marginLeft: "auto", background: "none", border: "none", color: "rgba(255,255,255,0.3)", cursor: "pointer", fontSize: 18, lineHeight: 1, padding: "6px 8px", transition: "color 0.2s" }}
          onMouseEnter={(e) => (e.currentTarget.style.color = "rgba(255,255,255,0.75)")}
          onMouseLeave={(e) => (e.currentTarget.style.color = "rgba(255,255,255,0.3)")}
        >×</button>
      </div>

      <div style={{ padding: "14px 16px", display: "flex", flexDirection: "column", gap: 16 }}>
        <div>
          <div style={{ fontSize: 9, letterSpacing: "0.14em", color: `${c}99`, marginBottom: 8, fontFamily: "var(--font-mono)" }}>NE YAPAR</div>
          <div style={{ display: "flex", flexDirection: "column", gap: 4 }}>
            {info.caps.map((cap) => (
              <div key={cap} style={{ display: "flex", alignItems: "flex-start", gap: 7 }}>
                <div style={{ width: 3, height: 3, borderRadius: "50%", background: `${c}99`, marginTop: 6, flexShrink: 0 }} />
                <span style={{ fontSize: 11.5, color: "rgba(255,255,255,0.6)", lineHeight: 1.55 }}>{cap}</span>
              </div>
            ))}
          </div>
        </div>

        {info.asks && info.asks.length > 0 && (
          <div>
            <div style={{ fontSize: 9, letterSpacing: "0.14em", color: `${c}99`, marginBottom: 8, fontFamily: "var(--font-mono)" }}>ÖRNEK İSTEKLER</div>
            <div style={{ display: "flex", flexWrap: "wrap", gap: 6 }}>
              {info.asks.map((task) => (
                <span key={task} style={{
                  padding: "4px 10px", background: `${c}0d`, border: `1px solid ${c}2a`,
                  borderRadius: 20, fontSize: 10.5, color: `${c}cc`,
                }}>{task}</span>
              ))}
            </div>
          </div>
        )}

        <div style={{ display: "flex", alignItems: "center", gap: 7, borderTop: `1px solid ${c}1a`, paddingTop: 12 }}>
          <span style={{ width: 7, height: 7, borderRadius: "50%", background: status.color, boxShadow: `0 0 8px ${status.color}` }} />
          <span style={{ fontSize: 9.5, letterSpacing: "0.1em", color: "rgba(255,255,255,0.45)", textTransform: "uppercase" }}>{status.text}</span>
        </div>
      </div>
    </div>
  );
}

/* ── The world ── */
export default function ApexWorld() {
  const [selected, setSelected] = useState<NodeSel | null>(null);
  const [reduced, setReduced] = useState(false);

  // A tap cycles idle → thinking → speaking → idle. That state drives the
  // backdrop, the light-cast and the reasoning web's activity level.
  const [showState, setShowState] = useState<OrbState>("idle");
  const showTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const orbState: OrbState = showState;

  const boost = () => {
    const next: OrbState = showState === "idle" ? "thinking" : showState === "thinking" ? "speaking" : "idle";
    setShowState(next);
    if (showTimer.current) clearTimeout(showTimer.current);
    showTimer.current = setTimeout(() => setShowState("idle"), 8000);
  };
  useEffect(() => () => { if (showTimer.current) clearTimeout(showTimer.current); }, []);

  // Single entry point for opening an agent, shared by the SVG graph and the
  // hidden accessible list, so both routes behave identically.
  const openAgent = (n: NodeSel) => {
    setSelected(n);
  };

  useEffect(() => {
    const mq = window.matchMedia("(prefers-reduced-motion: reduce)");
    const apply = () => setReduced(mq.matches);
    apply();
    mq.addEventListener("change", apply);
    return () => mq.removeEventListener("change", apply);
  }, []);

  // orb tap cycle → the web's activity level (same states the app streams)
  const webState = orbState === "thinking" ? "processing" : orbState === "speaking" ? "speaking" : "standby";

  return (
    <div style={{ position: "absolute", inset: 0, overflow: "hidden", userSelect: "none" }}>
      {/* backdrop - the app's EXACT stack (Chat.jsx dark mode): base radial page
          gradient, waves at 0.12, the cyan breathing glow behind the orb, and the
          dark moat disc directly behind the particle cloud that makes it pop. */}
      <div aria-hidden="true" style={{
        position: "absolute", inset: 0,
        background: "radial-gradient(ellipse 95% 88% at 50% 42%, #122c43 0%, #0c1d30 38%, #07111f 72%, #050b14 100%)",
      }} />

      {/* background waves - the app's WebGL shader at the app's opacity */}
      {!reduced && (
        <div aria-hidden="true" style={{ position: "absolute", inset: 0, zIndex: 0 }}>
          <ShaderBackground opacity={0.12} voiceActive={orbState === "speaking"} gold={false} />
        </div>
      )}

      {/* cyan LIGHT-CAST - app copy exactly: mixBlendMode screen (only ever LIFTS the
          navy, never darkens), brightens while speaking. The app has NO dark moat disc
          in dark mode - that layer is its light-theme "reactor well" only. */}
      <div aria-hidden="true" style={{
        position: "absolute", inset: 0, zIndex: 1, pointerEvents: "none", mixBlendMode: "screen",
        background: `radial-gradient(circle at 50% 42%, rgba(13,210,255,${orbState === "speaking" ? 0.30 : 0.18}) 0%, rgba(13,170,228,0.08) 30%, rgba(8,17,31,0) 62%)`,
        transition: "background 0.6s ease",
      }} />

      {/* the reasoning web - app z-order: web (z13) sits BELOW the orb canvas (z15),
          so the bloom haze washes over the lines near the centre, exactly like the app */}
      {/* ReasoningWeb is a verbatim copy from the Apex app: its 18 agent nodes are
          imperative SVG hit-areas with no tabindex, inside an svg[role=img] that
          collapses the whole graph into a single image. Rather than edit the copy,
          the graph is marked decorative here and the same onSelect path is exposed
          through the equivalent list of real buttons below. */}
      <div aria-hidden="true" style={{ position: "absolute", inset: 0, zIndex: 2, pointerEvents: "none" }}>
        <ReasoningWeb
          state={webState}
          mode="full"
          coreless
          onSelect={(n: NodeSel) => { openAgent(n); }}
        />
      </div>

      {/* Keyboard and screen-reader equivalent of the agent graph. */}
      <nav className="visually-hidden" aria-label="Apex ajanları">
        <ul>
          {ROSTER.map((a) => (
            <li key={a.key}>
              <button type="button" onClick={() => openAgent({ key: a.key, name: a.name, color: a.color })}>
                {a.name} - {INFO[a.key]?.role ?? "Uzman"}
              </button>
            </li>
          ))}
        </ul>
      </nav>

      {/* the core - painted ABOVE the web (app order); display-only, the tap target
          is the circular disc below so agent nodes near the ring stay clickable */}
      <div style={{ position: "absolute", left: "50%", top: "50%", width: "min(560px, 58vw)", height: "min(500px, 56vw, 70vh)", transform: "translate(-50%, -50%)", zIndex: 3, pointerEvents: "none" }}>
        <ApexHeroOrb state={orbState} interactive={false} />
      </div>

      {/* central tap disc - covers the ring only (nodes orbit outside it) */}
      <div
        role="button"
        tabIndex={0}
        aria-label="Apex çekirdeği - enerjilendirmek için dokunun"
        onClick={boost}
        onKeyDown={(e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); boost(); } }}
        onMouseDown={(e) => e.preventDefault()}
        style={{
          position: "absolute", left: "50%", top: "50%", transform: "translate(-50%, -50%)",
          width: "min(340px, 36vw)", height: "min(340px, 36vw)", borderRadius: "50%",
          zIndex: 4, cursor: "pointer", background: "transparent", border: "none", userSelect: "none",
        }}
      />

      {/* equalizer + STANDBY cluster */}
      <OrbStatusBar state={orbState} />

      {selected && <AgentOverview sel={selected} onClose={() => setSelected(null)} />}
    </div>
  );
}
