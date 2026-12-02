// Public values only: a Google OAuth client ID and a URL are not secrets.
// Override at build time with VITE_GOOGLE_CLIENT_ID / VITE_DASHBOARD_API_URL.
export const config = {
  googleClientId:
    import.meta.env.VITE_GOOGLE_CLIENT_ID ??
    '494380619284-fltojkn6lv0livosiri1gldd55lcfda5.apps.googleusercontent.com',
  apiBaseUrl:
    import.meta.env.VITE_DASHBOARD_API_URL ?? 'https://api.purchases.smaschool.org/webhook/dashboard-api',
  schoolDomain: 'smaschool.org',
};
