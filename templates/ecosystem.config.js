// Save in your APP repo root as: ecosystem.config.js
// Used by templates/deploy.yml (pm2 deploys). The "name" must match PM2_NAME there.
//
// pm2 does NOT read .env by itself, so we let Node load it (Node 20.6+).
// Put runtime secrets in ~/apps/<name>/.env on the server, never in git.

module.exports = {
  apps: [
    {
      name: 'myapp',
      script: 'dist/index.js',          // Next.js: script 'node_modules/next/dist/bin/next', args 'start -p 3000'
      cwd: __dirname,
      node_args: '--env-file=.env',

      // cluster = pm2 reload is zero-downtime. Use 'fork' + instances 1 for
      // apps that cannot run in cluster mode (websockets with local state, cron jobs).
      exec_mode: 'cluster',
      instances: 2,                     // server has 4 cores; leave room for DBs

      env: { NODE_ENV: 'production', PORT: 3000 },

      max_memory_restart: '800M',
      kill_timeout: 5000,               // time to finish in-flight requests on reload
      // wait_ready: true,              // optional: app calls process.send('ready') when listening
      // listen_timeout: 10000,

      autorestart: true,
      max_restarts: 10,
      min_uptime: '10s',
      time: true,                       // timestamps in logs
    },
  ],
};
