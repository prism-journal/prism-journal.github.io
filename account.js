/* The journal site is static, so it has no idea who is reading it. Rather than
   pull the whole auth library onto a public page, this reads the session
   Supabase already stored in localStorage and swaps the account links
   synchronously — no flash of "Sign in" for someone who is signed in. The
   library is fetched only if they actually click Sign out, because clearing
   localStorage alone would leave the refresh token alive on the server. */
(function () {
  var URL_ = "https://pmlicwkwdeneosijrggu.supabase.co";
  var KEY  = "sb-pmlicwkwdeneosijrggu-auth-token";

  function readSession() {
    try {
      var raw = localStorage.getItem(KEY);
      if (!raw) return null;
      if (raw.indexOf("base64-") === 0) raw = atob(raw.slice(7));
      var s = JSON.parse(raw);
      s = s && s.currentSession ? s.currentSession : s;
      return s && s.access_token ? s : null;
    } catch (e) { return null; }
  }

  var s = readSession();
  if (!s) return;

  var u = s.user || {};
  var name = (u.user_metadata && u.user_metadata.full_name) || u.email || "your account";

  var top = document.getElementById("acct-top");
  if (top) top.innerHTML =
    '<span class="who">' + escapeHtml(name) + '</span>' +
    '<a class="tb-cta" href="/portal.html">Editorial portal</a>' +
    '<button type="button" class="linklike" data-signout>Sign out</button>';

  var rail = document.getElementById("acct-rail");
  if (rail) rail.innerHTML =
    '<a class="primary" href="/portal.html">Editorial portal</a>' +
    '<button type="button" class="linklike" data-signout>Sign out</button>';

  var mobile = document.getElementById("drawer-account");
  if (mobile) mobile.innerHTML = '<button type="button" data-signout>Sign out</button>';
  document.querySelectorAll("[data-signout]").forEach(function (b) {
    b.addEventListener("click", async function () {
      b.disabled = true; b.textContent = "Signing out…";
      try {
        var m = await import("https://esm.sh/@supabase/supabase-js@2");
        await m.createClient(URL_, "sb_publishable_eJW3TwTx6h7LywJLk30jfw_PIKnJdw0")
               .auth.signOut();
      } catch (e) {
        localStorage.removeItem(KEY);   // network down: at least clear this device
      }
      location.reload();
    });
  });

  function escapeHtml(t) {
    return String(t).replace(/[&<>"']/g, function (c) {
      return { "&":"&amp;", "<":"&lt;", ">":"&gt;", '"':"&quot;", "'":"&#39;" }[c];
    });
  }
})();
