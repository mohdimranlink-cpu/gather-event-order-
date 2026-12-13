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
  event.waitUntil(self.registration.showNotification(payload.title || "Gather Orders: New team order", {
    body: payload.body || "A staff member saved an order.",
    icon: "./app-icon-192.png",
    badge: "./app-icon-192.png",
    tag: payload.tag || "team-order",
    data: { url: self.registration.scope }
  }));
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
