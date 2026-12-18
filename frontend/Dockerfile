FROM node:24.24.0-bookworm-slim@sha256:115c0283a4266dd3efe6c0cd3841738842d8fd66fb8b4fd2eebbaee2ff7d27b8 AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY angular.json tsconfig.json ./
COPY src ./src
RUN npm run build:local

FROM nginx:1.30.1-alpine@sha256:c819f83c54b0361f5557601bf5eb4943d09360e7a7fdf426afc466570f45874d
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist/fraud-console/browser/ /usr/share/nginx/html/
EXPOSE 8080
