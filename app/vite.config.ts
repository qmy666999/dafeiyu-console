import { defineConfig } from 'vite';

// 预览时把 /api 转发到本机的控制台后端，这样网页和控制台同源，
// 不用给后端加 CORS，token 也照常走 Authorization 头。
export default defineConfig({
  server: {
    host: '127.0.0.1',
    port: 4173,
    proxy: {
      '/api': {
        target: 'http://127.0.0.1:9200',
        changeOrigin: false,
      },
    },
  },
  preview: {
    host: '127.0.0.1',
    port: 4173,
    proxy: {
      '/api': {
        target: 'http://127.0.0.1:9200',
        changeOrigin: false,
      },
    },
  },
});
