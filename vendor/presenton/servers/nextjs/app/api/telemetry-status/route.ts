import { NextResponse } from "next/server";

export const dynamic = "force-dynamic";

// Homelab build: anonymous telemetry (Mixpanel) is always off.
export async function GET() {
  return NextResponse.json({ telemetryEnabled: false });
}
