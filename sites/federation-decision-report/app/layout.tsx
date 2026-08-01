import type { Metadata } from "next";
import { headers } from "next/headers";
import { Geist, Geist_Mono } from "next/font/google";
import "./globals.css";

const geistSans = Geist({
  variable: "--font-geist-sans",
  subsets: ["latin"],
});

const geistMono = Geist_Mono({
  variable: "--font-geist-mono",
  subsets: ["latin"],
});

export async function generateMetadata(): Promise<Metadata> {
  const requestHeaders = await headers();
  const host = requestHeaders.get("x-forwarded-host") ?? requestHeaders.get("host") ?? "mesh-loop-federation-decision.openai.site";
  const protocol = requestHeaders.get("x-forwarded-proto") ?? "https";
  const base = new URL(`${protocol}://${host}`);
  const description = "Three live Istio ambient spikes answer how B01 and B02 should federate without confusing gateway identity with workload identity.";

  return {
    metadataBase: base,
    title: "Mesh Loop Federation Decision",
    description,
    openGraph: {
      type: "website",
      title: "Mesh Loop Federation Decision",
      description,
      url: base,
      images: [{ url: new URL("/og.png", base).toString(), width: 1536, height: 1024, alt: "Mesh Loop federation decision: keep the meshes separate" }],
    },
    twitter: {
      card: "summary_large_image",
      title: "Mesh Loop Federation Decision",
      description,
      images: [new URL("/og.png", base).toString()],
    },
  };
}

export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) {
  return (
    <html lang="en">
      <body className={`${geistSans.variable} ${geistMono.variable}`}>{children}</body>
    </html>
  );
}
