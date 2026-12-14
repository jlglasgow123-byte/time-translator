import { timingSafeEqual } from 'node:crypto'

// Shared check for scheduled-job routes (Vercel cron, GitHub Actions). Vercel cron
// sends `Authorization: Bearer <CRON_SECRET>` automatically when CRON_SECRET is set.
// Compared in constant time so response timing cannot leak how much of a guess was right.
export type CronAuthResult = 'ok' | 'unauthorized' | 'misconfigured'

export function checkCronAuth(authorizationHeader: string | null): CronAuthResult {
  const secret = process.env.CRON_SECRET
  if (!secret) return 'misconfigured'

  const expected = Buffer.from(`Bearer ${secret}`)
  const received = Buffer.from(authorizationHeader ?? '')
  if (received.length !== expected.length) return 'unauthorized'
  return timingSafeEqual(received, expected) ? 'ok' : 'unauthorized'
}
