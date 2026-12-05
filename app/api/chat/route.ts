import { NextResponse } from "next/server";

export const runtime = "nodejs";

// Server-side only: the API key never reaches the browser.
// Works with any OpenAI-compatible endpoint (OpenAI, Gemini OpenAI-compat, Ollama at http://localhost:11434/v1).
const BASE = process.env.LLM_BASE_URL ?? "https://api.openai.com/v1";
const MODEL = process.env.LLM_MODEL ?? "gpt-4o-mini";
const KEY = process.env.LLM_API_KEY ?? "";

const SYSTEM = "Sen APEX asistanısın. Kullanıcıyla her zaman Türkçe konuş, kısa ve net yanıt ver. Hava durumu sorulursa get_weather aracını kullan.";

const tools = [
  {
    type: "function",
    function: {
      name: "get_weather",
      description: "Get the current weather for a city.",
      parameters: {
        type: "object",
        properties: { city: { type: "string", description: "City name, e.g. Istanbul" } },
        required: ["city"],
      },
    },
  },
];

type ChatMsg = { role: string; content: string | null; tool_calls?: unknown[]; tool_call_id?: string };
type ToolCall = { id: string; function: { name: string; arguments: string } };

async function getWeather(city: string): Promise<unknown> {
  const g = await fetch(`https://geocoding-api.open-meteo.com/v1/search?name=${encodeURIComponent(city)}&count=1&language=tr`);
  const gj = await g.json();
  const place = gj.results?.[0];
  if (!place) return { error: `Konum bulunamadı: ${city}` };

  const f = await fetch(
    `https://api.open-meteo.com/v1/forecast?latitude=${place.latitude}&longitude=${place.longitude}` +
      `&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m&timezone=auto`,
  );
  const fj = await f.json();
  const c = fj.current;
  if (!c) return { error: "Hava durumu verisi alınamadı." };
  return {
    city: place.name,
    country: place.country,
    observed_at: c.time,
    temperature_c: c.temperature_2m,
    feels_like_c: c.apparent_temperature,
    humidity_pct: c.relative_humidity_2m,
    wind_kmh: c.wind_speed_10m,
    weather_code_wmo: c.weather_code,
  };
}

export async function POST(req: Request) {
  if (!KEY) {
    return NextResponse.json({ error: "Sohbet için LLM_API_KEY ortam değişkeni tanımlı değil." }, { status: 500 });
  }

  let body: { messages?: { role: string; content: string }[] };
  try {
    body = await req.json();
  } catch {
    return NextResponse.json({ error: "Geçersiz istek." }, { status: 400 });
  }

  const history: ChatMsg[] = (body.messages ?? [])
    .filter((m) => (m.role === "user" || m.role === "assistant") && typeof m.content === "string")
    .slice(-30)
    .map((m) => ({ role: m.role, content: m.content }));
  const convo: ChatMsg[] = [{ role: "system", content: SYSTEM }, ...history];

  try {
    for (let i = 0; i < 4; i++) {
      const r = await fetch(`${BASE}/chat/completions`, {
        method: "POST",
        headers: { "Content-Type": "application/json", Authorization: `Bearer ${KEY}` },
        body: JSON.stringify({ model: MODEL, messages: convo, tools, tool_choice: "auto" }),
      });
      if (!r.ok) {
        return NextResponse.json({ error: `LLM hatası (${r.status}).` }, { status: 502 });
      }
      const data = await r.json();
      const msg = data.choices?.[0]?.message;
      if (!msg) {
        return NextResponse.json({ error: "Boş yanıt alındı." }, { status: 502 });
      }

      const calls: ToolCall[] = msg.tool_calls ?? [];
      if (calls.length > 0) {
        convo.push({ role: "assistant", content: msg.content ?? null, tool_calls: calls });
        for (const call of calls) {
          let result: unknown;
          try {
            const args = JSON.parse(call.function.arguments || "{}");
            result = call.function.name === "get_weather"
              ? await getWeather(String(args.city ?? ""))
              : { error: "Bilinmeyen araç." };
          } catch {
            result = { error: "Araç çalıştırılamadı." };
          }
          convo.push({ role: "tool", tool_call_id: call.id, content: JSON.stringify(result) });
        }
        continue;
      }

      return NextResponse.json({ reply: msg.content ?? "" });
    }
    return NextResponse.json({ reply: "Üzgünüm, isteği tamamlayamadım." });
  } catch {
    return NextResponse.json({ error: "Sohbet servisine ulaşılamadı." }, { status: 502 });
  }
}
