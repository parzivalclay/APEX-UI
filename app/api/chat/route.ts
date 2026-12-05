import { NextResponse } from "next/server";

export const runtime = "nodejs";

// Server-side only: the API key never reaches the browser.
// Works with any OpenAI-compatible endpoint (OpenAI, Gemini OpenAI-compat, Ollama at http://localhost:11434/v1).
const BASE = process.env.LLM_BASE_URL ?? "https://api.openai.com/v1";
const MODEL = process.env.LLM_MODEL ?? "gpt-4o-mini";
const KEY = process.env.LLM_API_KEY ?? "";

const SYSTEM =
  "Sen APEX asistanısın. Kullanıcıyla her zaman Türkçe konuş, kısa ve net yanıt ver. " +
  "Hava durumu sorulursa get_weather aracını kullan. " +
  "Fiyat sorulursa (kripto, BIST hisseleri, ABD hisseleri) get_market_price aracını kullan: " +
  "BTC, ETH, SOL gibi kripto için market='crypto'; BIST hisseleri için market='bist' (ör. THYAO, GARAN); " +
  "ABD hisseleri için market='us' (ör. AAPL). Fiyatı para birimi ve veri zamanıyla birlikte ver. " +
  "Araç hata dönerse bunu kullanıcıya açıkça söyle, fiyat uydurma.";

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
  {
    type: "function",
    function: {
      name: "get_market_price",
      description:
        "Get the live price of a crypto asset, a Borsa Istanbul (BIST) stock, or a US stock. Crypto uses base symbols like BTC, ETH, SOL (quoted in USDT). BIST uses ticker codes like THYAO or GARAN (quoted in TRY). US uses tickers like AAPL or NVDA (quoted in USD).",
      parameters: {
        type: "object",
        properties: {
          symbol: { type: "string", description: "Ticker or base symbol, e.g. BTC, THYAO, AAPL" },
          market: { type: "string", enum: ["crypto", "bist", "us"], description: "Which market the symbol belongs to" },
        },
        required: ["symbol", "market"],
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

// Yahoo Finance public chart endpoint (no API key). Works for BIST (.IS suffix), US stocks and crypto (-USD suffix).
async function yahooPrice(yahooSym: string, market: string): Promise<unknown> {
  const r = await fetch(
    `https://query1.finance.yahoo.com/v8/finance/chart/${encodeURIComponent(yahooSym)}?range=1d&interval=1d`,
    { headers: { "User-Agent": "Mozilla/5.0" }, cache: "no-store" },
  );
  if (!r.ok) return { error: `Fiyat verisi alınamadı (${r.status}).` };
  const j = await r.json();
  const m = j.chart?.result?.[0]?.meta;
  if (!m || m.regularMarketPrice == null) return { error: `Sembol bulunamadı: ${yahooSym}` };
  const prev: number | undefined = m.chartPreviousClose ?? m.previousClose;
  const changePct = prev ? Number((((m.regularMarketPrice - prev) / prev) * 100).toFixed(2)) : null;
  return {
    symbol: yahooSym,
    name: m.shortName ?? m.longName ?? null,
    market,
    price: m.regularMarketPrice,
    currency: m.currency ?? null,
    change_pct_vs_prev_close: changePct,
    exchange: m.exchangeName ?? null,
    market_time: m.regularMarketTime ? new Date(m.regularMarketTime * 1000).toISOString() : null,
    source: "Yahoo Finance",
  };
}

// Binance public ticker (no API key). Falls back to Yahoo if Binance is unreachable from the server region.
async function cryptoPrice(sym: string): Promise<unknown> {
  try {
    const r = await fetch(`https://api.binance.com/api/v3/ticker/24hr?symbol=${sym}USDT`, { cache: "no-store" });
    if (r.ok) {
      const j = await r.json();
      return {
        symbol: sym,
        market: "crypto",
        price: Number(j.lastPrice),
        currency: "USDT",
        change_24h_pct: Number(Number(j.priceChangePercent).toFixed(2)),
        high_24h: Number(j.highPrice),
        low_24h: Number(j.lowPrice),
        source: "Binance",
        market_time: new Date().toISOString(),
      };
    }
  } catch {
    // fall through to Yahoo
  }
  return yahooPrice(`${sym}-USD`, "crypto");
}

async function getPrice(rawSymbol: string, market: string): Promise<unknown> {
  const sym = rawSymbol.trim().toUpperCase();
  if (!/^[A-Z0-9.\-]{1,15}$/.test(sym)) return { error: `Geçersiz sembol: ${rawSymbol}` };
  if (market === "crypto") return cryptoPrice(sym.replace(/-?USDT?$/, ""));
  if (market === "bist") return yahooPrice(`${sym}.IS`, "bist");
  if (market === "us") return yahooPrice(sym, "us");
  return { error: `Bilinmeyen piyasa: ${market}` };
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
            if (call.function.name === "get_weather") {
              result = await getWeather(String(args.city ?? ""));
            } else if (call.function.name === "get_market_price") {
              result = await getPrice(String(args.symbol ?? ""), String(args.market ?? ""));
            } else {
              result = { error: "Bilinmeyen araç." };
            }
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
