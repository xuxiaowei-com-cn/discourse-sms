import { withPluginApi } from "discourse/lib/plugin-api";

const SKIPPED_PATHS = ["/srv/pv"];

const SKIPPED_ROUTES = [
  "preferences.security",
  "login",
  "signup",
  "account-created",
  "activate-account",
  "password-reset",
  "confirm-email",
  "logout",
  "admin",
  "review",
  "wizard",
  "srv",
  "exception",
  "404",
];

function pathIsSkipped(path) {
  const normalized = (path || "").replace(/\/+$/, "") || "/";

  return SKIPPED_PATHS.some(
    (skipped) =>
      normalized === skipped ||
      normalized.endsWith(skipped) ||
      normalized.includes(`${skipped}/`)
  );
}

function routeIsSkipped(routeName) {
  return SKIPPED_ROUTES.some(
    (name) => routeName === name || routeName.startsWith(`${name}.`)
  );
}

// When enforcement is on, keep unbound members on the page where they can
// actually bind a phone number instead of letting them browse and hit errors.
export default {
  name: "sms-phone-binding-redirect",

  initialize(container) {
    const siteSettings = container.lookup("service:site-settings");
    const router = container.lookup("service:router");
    // Discourse keeps users who still owe required profile fields (or a
    // second factor) on a page of its own choosing. Older versions do not
    // expose this service, hence the optional lookup.
    const restrictedRouting = container.lookup("service:restricted-routing");

    if (
      !siteSettings.sms_enabled ||
      !siteSettings.sms_force_phone_binding_redirect
    ) {
      return;
    }

    withPluginApi((api) => {
      let redirecting = false;

      const enforce = () => {
        if (redirecting) {
          return;
        }

        const currentUser = api.getCurrentUser();
        if (!currentUser?.sms_phone_binding_required) {
          return;
        }

        // Redirecting away in that state is aborted by
        // Application#willTransition, which immediately replaces the current
        // route with core's target. Every replacement fires a page change,
        // so redirecting again would ping-pong forever and flood
        // /srv/pv with a beacon per cycle until a rate limiter answers 429.
        // Defer to core instead; once the gate is satisfied the next page
        // change picks the phone binding redirect up again.
        if (
          restrictedRouting?.isRestricted ||
          currentUser.needs_required_fields_check
        ) {
          return;
        }

        const currentPath = (
          window.location.pathname || router.currentURL
        ).split(/[?#]/)[0];
        if (pathIsSkipped(currentPath)) {
          return;
        }

        const routeName = router.currentRouteName;
        if (!routeName || routeIsSkipped(routeName)) {
          return;
        }

        redirecting = true;
        Promise.resolve(
          router.transitionTo("preferences.security", currentUser.username)
        ).finally(() => {
          redirecting = false;
        });
      };

      enforce();
      api.onPageChange(enforce);
    });
  },
};
