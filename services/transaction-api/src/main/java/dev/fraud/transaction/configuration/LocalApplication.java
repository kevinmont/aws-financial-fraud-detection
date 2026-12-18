package dev.fraud.transaction.configuration;

import dev.fraud.transaction.adapter.in.web.LocalRoutes;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.context.annotation.Bean;

@SpringBootApplication
public class LocalApplication {
    public static void main(String[] args) {
        if (!"local".equals(System.getenv("SPRING_PROFILES_ACTIVE"))) {
            throw new IllegalStateException("the web entry point requires the local profile");
        }
        SpringApplication.run(LocalApplication.class, args);
    }

    @Bean
    LocalRoutes localRoutes() {
        return new LocalRoutes(RuntimeWiring.local());
    }
}
