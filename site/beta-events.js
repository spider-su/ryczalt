// Only count an intentional click on an allowlisted beta link. Never impede navigation.
document.addEventListener("click", event => {
  if (!event.isTrusted || location.hash.startsWith("#it-v1=")) return;
  const link = event.target.closest?.("a[data-beta-event]");
  const kind = link?.dataset.betaEvent;
  if (kind !== "group" && kind !== "play") return;
  fetch("/beta-event/" + kind, {
    method: "POST", keepalive: true, credentials: "omit", referrerPolicy: "no-referrer"
  }).catch(() => {});
});
