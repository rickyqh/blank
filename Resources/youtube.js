// YouTube sends its video ads inside the answer that describes the video, so no list of addresses can stop them.
// This takes them out of that answer before the player reads it.
(() => {
  if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return;
  const ADS = ["adPlacements", "adSlots", "playerAds", "adBreakHeartbeatParams"];
  const clean = answer => {
    if (!answer || typeof answer !== "object") return answer;
    for (const one of Array.isArray(answer) ? answer : [answer, answer.playerResponse, answer.response])
      if (one && typeof one === "object") {
        for (const name of ADS) if (name in one) delete one[name];
        if (one.playerResponse && typeof one.playerResponse === "object") for (const name of ADS) delete one.playerResponse[name];
      }
    return answer;
  };
  const parse = JSON.parse;
  JSON.parse = function (...input) { return clean(parse.apply(this, input)); };
  const json = Response.prototype.json;
  Response.prototype.json = function () { return json.call(this).then(clean); };
  let first;
  try { Object.defineProperty(window, "ytInitialPlayerResponse", { configurable: true, get: () => first, set: value => { first = clean(value); } }); } catch {}
  // Should one slip through: press Skip, or go to its end.
  setInterval(() => {
    const player = document.querySelector(".html5-video-player.ad-showing");
    if (!player) return;
    player.querySelector(".ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern")?.click();
    const video = player.querySelector("video");
    if (video && Number.isFinite(video.duration) && video.duration > 0) video.currentTime = video.duration;
  }, 400);
})();
