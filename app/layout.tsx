import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "APEX-UI — Otonom ajan orb arayüzü",
  description:
    "Açık kaynaklı (MIT) animasyonlu orb ve akıl yürütme grafiği arayüzü. El yapımı SVG/CSS, 3D kütüphane yok.",
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="tr">
      <body>{children}</body>
    </html>
  );
}
