// ecosystem.config.js (Next.js + PM2)
// Put runtime secrets in the project's .env file, never in git. Next.js loads it itself.

module.exports = {
  apps: [
    {
      name: 'myapp',
      script: 'node_modules/next/dist/bin/next',
      args: 'start -H 127.0.0.1 -p 3000', // localhost only; Nginx handles public traffic
      cwd: __dirname,

      exec_mode: 'cluster',
      instances: 2,

      env: { NODE_ENV: 'production', PORT: 3000 },

      max_memory_restart: '800M',
      kill_timeout: 5000,

      autorestart: true,
      max_restarts: 10,
      min_uptime: '10s',
      time: true,
    },
  ],
};