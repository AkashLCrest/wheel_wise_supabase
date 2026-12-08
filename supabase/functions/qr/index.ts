// qr: the address printed in the WHEEL WISE™ booklet's QR codes (B22).
//
//   GET .../functions/v1/qr?c=<code>
//   GET .../functions/v1/qr?k=<KEY number>   (the QR printed on each KEY)
//
// Looks the code up in `qr_links` and redirects:
//   target is a web address (https://...)  → that address
//   target is an app screen (e.g. Wheel)   → wheelwise://qr/<code>, which
//                                             opens the app on that screen
// The printed QR never changes; the team repoints it by editing the row's
// `target` in the dashboard (no app release, no reprint). An unknown code
// gets a short "not active yet" page.
//
// A KEY QR (?k=WK100001) always redirects to wheelwise://key/<number>, which
// opens the app's KEY registration screen with the number filled in. The QR
// never carries the scratch-off code.
//
// Public (verify_jwt off): anyone who scans the booklet can open it.
import { createClient } from 'npm:@supabase/supabase-js@2.118.0';

const supabase = createClient(
  Deno.env.get('SUPABASE_URL')!,
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
  { auth: { persistSession: false, autoRefreshToken: false } },
);

const CODE = /^[a-z0-9_-]{1,64}$/;
const KEY_NUMBER = /^WK[0-9]{6,12}$/;

/** Trailing punctuation sneaks in when an address is copied from a sentence. */
function clean(value: string | null): string {
  return (value ?? '').trim().replace(/[.,;:!)'"]+$/, '');
}

function notActive(): Response {
  return new Response('This WHEEL WISE link is not active yet.', {
    status: 404,
    headers: { 'Content-Type': 'text/plain; charset=utf-8' },
  });
}

Deno.serve(async req => {
  if (req.method !== 'GET') {
    return new Response('Method not allowed', { status: 405 });
  }
  const params = new URL(req.url).searchParams;
  if (params.has('k')) {
    const keyNumber = clean(params.get('k')).toUpperCase();
    if (!KEY_NUMBER.test(keyNumber)) {
      return notActive();
    }
    return new Response(null, {
      status: 302,
      headers: { Location: `wheelwise://key/${keyNumber}` },
    });
  }
  const code = clean(params.get('c')).toLowerCase();
  if (!CODE.test(code)) {
    return notActive();
  }

  const { data, error } = await supabase
    .from('qr_links')
    .select('target')
    .eq('code', code)
    .maybeSingle();
  if (error) {
    return new Response('Please try again later.', { status: 503 });
  }
  if (!data) {
    return notActive();
  }

  const location = /^https:\/\//i.test(data.target)
    ? data.target
    : `wheelwise://qr/${code}`;
  return new Response(null, { status: 302, headers: { Location: location } });
});
