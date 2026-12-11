import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    include: ["test/**/*.test.ts"],
    environment: "node",
    env: {
      // What the Functions runtime provides; the Storage trigger needs a
      // default bucket when `src/index.ts` is loaded.
      FIREBASE_CONFIG:
        process.env["FIREBASE_CONFIG"] ??
        JSON.stringify({ projectId: "demo-fieldproof", storageBucket: "demo-fieldproof.appspot.com" }),
    },
  },
});
