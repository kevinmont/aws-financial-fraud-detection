package dev.fraud.transaction.application.port.out;

@FunctionalInterface
public interface TransactionIds {
    String next();
}
