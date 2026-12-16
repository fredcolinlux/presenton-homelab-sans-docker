import { NextResponse } from "next/server";

// Homelab build: no call to the GitHub API. Kept as a stub so old clients
// that still request it get a harmless answer.
export async function GET() {
  return NextResponse.json({ stars: null }, { status: 404 });
}
