FROM amazoncorretto:25.0.5-al2023@sha256:83f7ed2ed55120ab949ab43830485527d0597e5e2c3d76b280a2bd432d12d18e AS build
RUN dnf install -y unzip && dnf clean all
WORKDIR /build
COPY .mvn .mvn
COPY mvnw pom.xml ./
COPY src src
RUN ./mvnw -B -ntp -DskipTests package

FROM amazoncorretto:25.0.5-al2023-headless@sha256:59de9f6a9d900e1563ca3996baf4c4e3cceefb4bef25df465a0f270b45ecfdf6
WORKDIR /app
COPY --from=build /build/target/transaction-api-1.0.0-local.jar /app/transaction-api.jar
USER 10001:10001
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "/app/transaction-api.jar"]
