import type { Metadata } from "next";
import "./globals.css";

const title = "Mesh Loop — Manual Trust-Bundle Federation Architecture";
const description =
  "A standalone architecture guide for deliberate trust between independent Istio ambient meshes.";

export const metadata: Metadata = {
  title,
  description,
  openGraph: {
    title,
    description,
    type: "website",
  },
  twitter: {
    card: "summary",
    title,
    description,
  },
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
