const {
  FACEBOOK_SPONSORED_LABELS,
  FACEBOOK_SPONSORED_SELECTORS,
} = require("./rules");

function buildPlatformRuntimeScript(platformId, options = {}) {
  const key = String(platformId || "").toLowerCase();
  const adblockEnabled = options.adblockEnabled !== false;
  const hideFacebookSponsored = options.hideFacebookSponsored !== false;
  const cleanDiscordPromo = options.cleanDiscordPromo !== false;

  const fbSelectorsJson = JSON.stringify(FACEBOOK_SPONSORED_SELECTORS);
  const fbLabelsJson = JSON.stringify(FACEBOOK_SPONSORED_LABELS);

  return `(() => {
    if (window.__pineplayInjectedPlatform === ${JSON.stringify(key)}) {
      window.__pineplayAdblockFlags = {
        adblockEnabled: ${adblockEnabled},
        hideFacebookSponsored: ${hideFacebookSponsored},
        cleanDiscordPromo: ${cleanDiscordPromo}
      };
      return;
    }
    window.__pineplayInjectedPlatform = ${JSON.stringify(key)};
    window.__pineplayAdblockFlags = {
      adblockEnabled: ${adblockEnabled},
      hideFacebookSponsored: ${hideFacebookSponsored},
      cleanDiscordPromo: ${cleanDiscordPromo}
    };

    const PLATFORM = ${JSON.stringify(key)};
    const FB_SELECTORS = ${fbSelectorsJson};
    const FB_LABELS = ${fbLabelsJson};
    const DEBOUNCE_MS = 550;

    let timer = null;
    let ytWasAdPlaying = false;
    let ytSavedRate = 1;
    let ytSavedMuted = false;

    function runPass() {
      if (document.hidden) return;
      const flags = window.__pineplayAdblockFlags || {};
      if (!flags.adblockEnabled) return;

      if (PLATFORM === "youtube") {
        const skipBtn = document.querySelector(".ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern");
        if (skipBtn && typeof skipBtn.click === "function") {
          skipBtn.click();
        }
        const player = document.querySelector("#movie_player");
        const video = document.querySelector("video.html5-main-video");
        const isAd = Boolean(player && player.classList.contains("ad-showing"));
        if (video) {
          if (isAd) {
            if (!ytWasAdPlaying) {
              ytWasAdPlaying = true;
              ytSavedRate = video.playbackRate || 1;
              ytSavedMuted = Boolean(video.muted);
            }
            video.muted = true;
            if (video.playbackRate < 8) {
              try { video.playbackRate = 16; } catch {}
            }
            if (Number.isFinite(video.duration) && video.duration > 0.5 && video.currentTime < video.duration - 0.3) {
              try { video.currentTime = Math.max(0, video.duration - 0.25); } catch {}
            }
          } else if (ytWasAdPlaying) {
            ytWasAdPlaying = false;
            try { video.playbackRate = ytSavedRate || 1; } catch {}
            video.muted = ytSavedMuted;
          }
        }
      }

      if (PLATFORM === "facebook" && flags.hideFacebookSponsored) {
        const articles = document.querySelectorAll('div[role="article"]');
        for (const article of articles) {
          if (article.getAttribute("data-pineplay-sponsored-hidden") === "1") continue;
          let matched = false;
          for (const sel of FB_SELECTORS) {
            if (article.querySelector(sel)) {
              matched = true;
              break;
            }
          }
          if (!matched) {
            const spans = article.querySelectorAll('a[role="link"] span, span > b, span[dir="auto"]');
            for (const sp of spans) {
              const txt = (sp.textContent || "").trim();
              if (txt && FB_LABELS.includes(txt)) {
                matched = true;
                break;
              }
            }
          }
          if (matched) {
            article.setAttribute("data-pineplay-sponsored-hidden", "1");
          }
        }
      }

      if (PLATFORM === "tiktok") {
        const banners = document.querySelectorAll('[class*="Promo"], [class*="GetApp"], [data-e2e="feed-ad-tag"]');
        for (const el of banners) {
          if (el.closest('[data-e2e="feed-video"]')) continue;
          el.style.display = "none";
        }
      }
    }

    function schedulePass() {
      if (document.hidden || timer) return;
      timer = setTimeout(() => {
        timer = null;
        runPass();
      }, DEBOUNCE_MS);
    }

    const observer = new MutationObserver(() => {
      schedulePass();
    });
    if (document.documentElement) {
      observer.observe(document.documentElement, { childList: true, subtree: true });
    }

    document.addEventListener("visibilitychange", () => {
      if (document.hidden && timer) {
        clearTimeout(timer);
        timer = null;
      } else if (!document.hidden) {
        schedulePass();
      }
    });

    if (PLATFORM === "tiktok") {
      window.addEventListener("keydown", (ev) => {
        const tag = (ev.target && ev.target.tagName ? ev.target.tagName : "").toLowerCase();
        if (tag === "input" || tag === "textarea" || (ev.target && ev.target.isContentEditable)) return;
        if (ev.key === "ArrowDown" || ev.key === "ArrowUp") {
          window.scrollBy({
            top: ev.key === "ArrowDown" ? window.innerHeight * 0.85 : -window.innerHeight * 0.85,
            behavior: "smooth",
          });
        }
      });
    }

    runPass();
  })();`;
}

module.exports = {
  buildPlatformRuntimeScript,
};
