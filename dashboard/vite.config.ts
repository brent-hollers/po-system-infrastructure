import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// Served from /dashboard/ on the existing CloudFront site, beside the current
// request form at /, until the rebuild replaces it.
export default defineConfig({
  base: '/dashboard/',
  plugins: [react()],
  server: { port: 5173, strictPort: true },
});
