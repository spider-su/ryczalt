import { configDefaults, defineConfig } from 'vitest/config';

export default defineConfig({
  resolve: { alias: { 'react-native': 'react-native-web' } },
  test: {
    environment: 'node',
    setupFiles: ['./vitest.setup.ts'],
    // Worker tests use node:test and run in Promotional site CI.
    exclude: [...configDefaults.exclude, 'workers/beta-events.test.mjs']
  }
});
