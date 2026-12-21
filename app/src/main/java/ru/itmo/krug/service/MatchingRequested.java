package ru.itmo.krug.service;

/** A committed change made an item's exchange opportunities worth revisiting. */
record MatchingRequested(long itemId) {}
