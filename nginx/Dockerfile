# --platform=$BUILDPLATFORM: the React build is arch-neutral, don't run npm under QEMU.
FROM --platform=$BUILDPLATFORM node:20-alpine AS build
WORKDIR /app
COPY pastebin-frontend/package*.json ./
RUN npm ci
COPY pastebin-frontend/ ./
RUN npm run build

FROM nginx:alpine
COPY nginx/nginx.conf /etc/nginx/conf.d/default.conf
COPY nginx/security-headers.conf /etc/nginx/security-headers.conf
COPY --from=build /app/build /usr/share/nginx/html
