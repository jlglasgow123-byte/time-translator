import { NextRequest, NextResponse } from 'next/server'
import { runAtlassianReport } from '@/lib/atlassian-reporting'
import { checkCronAuth } from '@/lib/cron-auth'

// Scheduled weekly in vercel.json (NOT pg_cron — see 202606040002_atlassian_report_cron.sql).
// Authenticated by CRON_SECRET header — no user session available.
// Deliberately POST-only for now: Vercel cron calls with GET, so the schedule is inert
// until the "Atlassian says account closed" handling is made safe (improvement plan WP3).
export async function POST(req: NextRequest) {
  const auth = checkCronAuth(req.headers.get('authorization'))
  if (auth === 'misconfigured') {
    console.error('[atlassian-report] CRON_SECRET env var not set')
    return NextResponse.json({ error: 'Server misconfiguration' }, { status: 500 })
  }
  if (auth !== 'ok') {
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
  }

  console.log('[atlassian-report] job started')

  try {
    const summary = await runAtlassianReport()
    console.log('[atlassian-report] job complete', summary)
    return NextResponse.json({ ok: true, summary })
  } catch (err) {
    console.error('[atlassian-report] unhandled error', err)
    return NextResponse.json({ error: String(err) }, { status: 500 })
  }
}
