This is a [Next.js](https://nextjs.org) project bootstrapped with [`create-next-app`](https://nextjs.org/docs/app/api-reference/cli/create-next-app).

## Getting Started

First, run the development server:

```bash
npm run dev
# or
yarn dev
# or
pnpm dev
# or
bun dev
```

Open [http://localhost:3000](http://localhost:3000) with your browser to see the result.

## Backend API

The portal uses the deployed API by default. To override it for local backend
development, create `.env.local` and set `NEXT_PUBLIC_API_URL` to the local
NestJS backend:

```env
NEXT_PUBLIC_API_URL=http://localhost:5000/api
```

For testing from a phone on the same Wi-Fi, open the frontend using your
computer's LAN address (for example, `http://192.168.1.20:3000`) instead of
`localhost`. The frontend then targets the same computer at port `5000`.
Configure the backend `CORS_ORIGINS` to include that frontend origin (for
example, `http://192.168.1.20:3000`) and restart both development servers.

Start the backend in a separate terminal from `../kredo-portal-backend` after
configuring its `.env` and MongoDB connection:

```bash
npm run start:dev
```

Then run the frontend with `npm run dev`. Sign in using the credentials configured
through the backend's `MASTER_EMAIL`/`MASTER_PASSWORD` or
`PARTNER_EMAIL`/`PARTNER_PASSWORD` environment variables. The frontend fetches
partner and master workspace data from the API and persists mutations through the
corresponding API endpoints.

You can start editing the page by modifying `app/page.tsx`. The page auto-updates as you edit the file.

This project uses [`next/font`](https://nextjs.org/docs/app/building-your-application/optimizing/fonts) to automatically optimize and load [Geist](https://vercel.com/font), a new font family for Vercel.

## Install as a PWA

The production site includes a web app manifest and service worker. Deploy it over
HTTPS (or run the production server on `localhost`), then use the browser's
**Install app** or **Add to Home Screen** option. The service worker caches the
app's static assets and an offline notice; authenticated pages and API responses
are not cached.

The portal layout uses responsive Tailwind breakpoints, with a compact bottom
navigation on phones and the full sidebar on larger screens. For a production
PWA check on localhost, run `npm run build` and then `npm run start`.

## Learn More

To learn more about Next.js, take a look at the following resources:

- [Next.js Documentation](https://nextjs.org/docs) - learn about Next.js features and API.
- [Learn Next.js](https://nextjs.org/learn) - an interactive Next.js tutorial.

You can check out [the Next.js GitHub repository](https://github.com/vercel/next.js) - your feedback and contributions are welcome!

## Deploy on Vercel

Deploy this Next.js project as a Vercel project with `kredo-platform` as its
project root. Vercel detects Next.js automatically. Set `NEXT_PUBLIC_API_URL`
in the Vercel project's Production (and Preview, if needed) environment
variables to the deployed backend URL, including `/api`, for example:

```env
NEXT_PUBLIC_API_URL=https://kredo-backend.omnisuiteai.com/api
```

The frontend falls back to this production backend URL when the environment
variable is missing. Set the variable explicitly in Vercel if your backend
uses a different domain, then redeploy so Next.js includes it in the build.

Deploy `kredo-portal-backend` to the VPS using the deployment instructions in
its README, or use its Vercel deployment instructions if preferred. Configure
MongoDB, SMTP, master account, and CORS environment variables as described in
the backend README. Never commit `.env`.

After both deployments finish, test sign-in, portal API requests, signup, and
password recovery on the HTTPS frontend.

## Deploy to the VPS

From the server checkout, run the same commands for the first deployment and for updates:

```bash
cd /var/www/kredo-portal-frontend
git pull --ff-only
sudo ./deploy.sh
```

The script deploys the checked-out commit on Ubuntu or Debian with systemd. It
reuses compatible system dependencies and installs missing ones. It reuses the
previous release's npm dependencies when the lockfile and Node/npm versions
match. A production build must pass before the script switches releases. PM2
runs Next.js as the dedicated `kredo-portal` user on `127.0.0.1:4072`.
Nginx serves the portal and forwards same-origin `/api/` requests to the
production backend. An explicitly exported `NEXT_PUBLIC_API_URL` overrides
`/api` for a build.

Point both `partners.kredo.au` and `www.partners.kredo.au` at the VPS and allow
inbound TCP 80 and 443. Certbot issues and renews a separate certificate for
each hostname. Set `CERTBOT_EMAIL` for a new ACME account if you want to use a
contact address. If DNS is still pending, the script returns status `2` after
verifying the app through Nginx on loopback. Run it again after DNS resolves
to activate public HTTPS and HTTP redirects.

Check the site after deployment with `curl -fsS https://partners.kredo.au/ -o /dev/null`.
View logs with `sudo -u kredo-portal -H pm2 logs kredo-portal`. If the script
installed PM2, use `/opt/kredo-portal/pm2/bin/pm2` and include
`/opt/kredo-portal/node/bin` on `PATH`.
