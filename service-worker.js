self.addEventListener("install", event => {
  event.waitUntil(self.skipWaiting());
});

self.addEventListener("activate", event => {
  event.waitUntil(self.clients.claim());
});

self.addEventListener("push", event => {
  let payload = {};
  try {
    payload = event.data ? event.data.json() : {};
  } catch (error) {
    console.error("Could not parse a team order push notification:", error);
  }
  const options = {
    body: payload.body || "A staff member saved an order.",
    icon: "./app-icon-192.png",
    badge: "./app-icon-192.png",
    tag: "team-order",
    data: { url: self.registration.scope }
  };
  event.waitUntil(self.registration.showNotification(payload.title || "Gather Orders: Order saved", options));
});

self.addEventListener("notificationclick", event => {
  event.notification.close();
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
    for (const client of windows) {
      if ("focus" in client) {
        await client.focus();
        return;
      }
    }
    await self.clients.openWindow(event.notification.data && event.notification.data.url || self.registration.scope);
  })());
});
