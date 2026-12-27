# First phase: Build the React web app
FROM node:16-alpine as builder
WORKDIR '/app'
COPY package.json .
# installs dependencies from package.json
RUN npm install 
COPY . .
# Workaround for ESLint jest/globals error
ENV DISABLE_ESLINT_PLUGIN=true
# Creates a production-ready version of the React app in /app/build
RUN npm run build

##########################################################################

# Second phase: Serve the React web app with Nginx
FROM nginx
EXPOSE 80
# Copies static build artifacts into Nginx's serving directory (Built in Nginx path)
COPY --from=builder /app/build /usr/share/nginx/html
# No need to Run Nginx explicitly, as it is the default command for the Nginx image