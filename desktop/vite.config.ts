import path from "node:path";
import { defineConfig } from "vite";
import solid from "@solidjs/vite-plugin";

export default defineConfig({
  plugins: [solid()],
  clearScreen: false,
  resolve: {
    alias: { "~": path.resolve(import.meta.dirname, "./src") },
  },
  server: { port: 1440, strictPort: true },
  build: { target: "es2021", outDir: "dist", emptyOutDir: true },
});
