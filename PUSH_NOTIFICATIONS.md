# Team order push notifications

The app can send a system notification to every staff device that has enabled notifications, even when the app is closed. Notifications are sent only for the specific order an employee submits with **Save order**; draft autosaves and other order updates do not send team alerts. Only one order alert is kept in the notification tray at a time: saving another order replaces the previous alert. Push delivery needs a one-time Supabase setup, and each staff member must enable notifications separately on each phone or computer.

Employees can edit draft orders only. After **Save order**, an order cannot be edited or deleted by employees. Run the updated `supabase-setup.sql` on existing installations to apply the database restrictions.

## Supabase setup

1. Run `supabase-setup.sql` in the Supabase SQL Editor. This creates the private push-subscription table and its employee-only policies.
2. Generate a VAPID key pair with `npx web-push generate-vapid-keys`. Generate a random webhook secret with `openssl rand -hex 32`.
3. From the repository root, deploy the Edge Function with its secrets:

   ```powershell
   supabase secrets set --project-ref zvgbfqezqoxmbbwhwgzc `
     VAPID_PUBLIC_KEY="<public-key>" `
     VAPID_PRIVATE_KEY="<private-key>" `
     VAPID_SUBJECT="mailto:admin@example.com" `
     PUSH_WEBHOOK_SECRET="<random-secret>"
   supabase functions deploy order-push --project-ref zvgbfqezqoxmbbwhwgzc --no-verify-jwt
   ```

   Supabase provides `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` to Edge Functions. Do not put the private VAPID key, webhook secret, or service-role key in the app.
4. In Supabase, create a Database Webhook for `public.event_orders`, on **INSERT** and **UPDATE**, using HTTP **POST** to:

   `https://zvgbfqezqoxmbbwhwgzc.supabase.co/functions/v1/order-push`

   Add these headers:

   - `Authorization`: `Bearer <the same random secret used for PUSH_WEBHOOK_SECRET>`
   - `Content-Type`: `application/json`

5. Publish the app over HTTPS after updating `index.html` and `service-worker.js`.

## Staff setup

Each employee signs in on each device, opens **Reminders**, selects **Enable order and reminder notifications**, and allows notifications in the browser or operating system. On iPhone and iPad, install the app to the Home Screen first; Web Push requires iOS/iPadOS 16.4 or newer. Keep browser/OS notifications enabled for this site.

In-app live alerts still appear while the app is open. System order notifications come from push delivery, avoiding a second system alert from the live connection. Push delivery depends on the device's browser/OS support and notification permission.
