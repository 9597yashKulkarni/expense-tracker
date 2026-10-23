# Inbound email setup (bank alert forwarding)

Each user gets a unique address:

```text
alerts+<32-char-hex-token>@<INBOUND_EMAIL_DOMAIN>
```

The token is stored on `users.inbound_email_token`. The Flutter **Import → Email** tab shows the address and lets you set the default expense account for webhook imports.

## API environment

| Variable | Purpose |
|----------|---------|
| `INBOUND_EMAIL_DOMAIN` | Domain part after `@` (must match your mail routing) |
| `INBOUND_EMAIL_WEBHOOK_SECRET` | Shared secret for `POST /webhooks/inbound-email` |

## Webhook contract

```http
POST /webhooks/inbound-email?secret=YOUR_SECRET
Content-Type: application/json

{
  "from": "alerts@hdfcbank.net",
  "to": "alerts+<user-token>@alerts.yourdomain.com",
  "subject": "Debit alert",
  "text": "Rs. 450 debited on 24-10-2026 UPI-Swiggy"
}
```

Auth: query `secret` or header `x-webhook-secret` must match `INBOUND_EMAIL_WEBHOOK_SECRET`. If the secret env is empty, the webhook accepts any caller (dev only).

User resolution: extract token from `to` / `recipient` local part `alerts+<token>@…`.

## Option A — Cloudflare Email Routing + Worker

1. Add your domain to Cloudflare and enable **Email Routing**.
2. Create a catch-all or rule that forwards `alerts+*@yourdomain.com` to a Worker.
3. Worker parses the raw message (or use a third-party parser), then:

```javascript
await fetch('https://your-api.example.com/webhooks/inbound-email?secret=...', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({
    from: message.from,
    to: message.to,
    subject: message.subject,
    text: message.text,
  }),
});
```

4. Set `INBOUND_EMAIL_DOMAIN=yourdomain.com` on the API.

## Option B — Mailgun inbound route

1. Add domain in Mailgun, configure MX.
2. Create a **Route** matching `match_recipient("alerts.*@yourdomain.com")`.
3. Action: forward to your API URL or use Mailgun’s HTTP POST to your webhook with `recipient`, `sender`, `subject`, `body-plain`.

Map Mailgun fields to the JSON shape above.

## Manual / iOS testing

Use **Import → Email → paste body** (`POST /imports/email`) without configuring SMTP. Same parser as the webhook.

## Logs

Successful and empty parses are recorded in `email_ingest_log` (preview, counts). Useful for debugging forwarders.
