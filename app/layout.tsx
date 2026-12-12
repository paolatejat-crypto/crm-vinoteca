import type { Metadata } from "next";
import { Geist, Geist_Mono } from "next/font/google";
import Link from "next/link";
import "./globals.css";

const geistSans = Geist({ variable: "--font-geist-sans", subsets: ["latin"] });
const geistMono = Geist_Mono({ variable: "--font-geist-mono", subsets: ["latin"] });

export const metadata: Metadata = {
  title: "CRM · Vinoteca Lumbre",
  description: "Fuente única de verdad de clientes de una vinoteca (proyecto con datos inventados)",
};

const NAV = [
  ["/", "Inicio"],
  ["/contacts", "Contactos"],
  ["/segments", "Segmentos"],
  ["/quality", "Calidad de datos"],
  ["/model", "Modelo y regla de identidad"],
] as const;

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html lang="es" className={`${geistSans.variable} ${geistMono.variable} h-full antialiased`}>
      <body className="min-h-full flex flex-col font-sans">
        <header className="border-b border-stone-200 bg-white">
          <div className="mx-auto max-w-6xl px-4 py-3 flex flex-wrap items-center gap-x-6 gap-y-2">
            <Link href="/" className="font-semibold text-wine">🍷 Vinoteca Lumbre · CRM</Link>
            <nav className="flex flex-wrap gap-4 text-sm">
              {NAV.map(([href, label]) => (
                <Link key={href} href={href} className="text-stone-700 hover:text-wine">{label}</Link>
              ))}
            </nav>
          </div>
        </header>
        <main className="mx-auto w-full max-w-6xl px-4 py-6 flex-1">{children}</main>
        <footer className="border-t border-stone-200 py-4 text-center text-xs text-stone-500">
          Proyecto académico. Negocio y datos 100 % inventados: ninguna persona de esta web existe.
        </footer>
      </body>
    </html>
  );
}
