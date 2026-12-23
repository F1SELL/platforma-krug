package ru.itmo.krug.domain;

import java.time.Instant;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.Collection;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.function.LongFunction;

/** Selects item-disjoint directed cycles before any of their items are reserved. */
public final class ExchangeBatchOptimizer {
    public static final int CYCLES_PER_START = 8;
    public static final int MAX_STARTS = 24;
    static final int EXACT_CANDIDATES = 16;
    static final int MAX_SEARCH_STATES = 50_000;

    private static final Comparator<Link> WISH_PRIORITY = Comparator
            .comparing(Link::conditionMatches).reversed()
            .thenComparing(Link::wishCreatedAt)
            .thenComparingLong(Link::wishId);
    private static final Comparator<Cycle> CYCLE_ORDER =
            (a, b) -> compareLists(a.links(), b.links(), Comparator.comparingLong(Link::itemId), false);

    private ExchangeBatchOptimizer() {}

    /** Each link offers itemId, and receives the next item in the cycle. */
    public record Link(long itemId, int ownerId, long wishId, Instant wishCreatedAt, boolean conditionMatches) {}

    public record Cycle(List<Link> links) {
        public Cycle {
            // Rotate the items and their wishes together. Reversing direction
            // changes the exchange and must never be treated as the same cycle.
            int start = 0;
            for (int i = 1; i < links.size(); i++) {
                if (links.get(i).itemId() < links.get(start).itemId()) start = i;
            }
            List<Link> canonical = new ArrayList<>(links.size());
            canonical.addAll(links.subList(start, links.size()));
            canonical.addAll(links.subList(0, start));
            links = List.copyOf(canonical);
        }

        public List<Long> itemIds() {
            return links.stream().map(Link::itemId).toList();
        }

        public List<Long> wishIds() {
            return links.stream().map(Link::wishId).toList();
        }
    }

    public record Selection(List<Cycle> cycles, int visitedStates, boolean exhaustive) {}

    /** Include intersecting alternatives reachable from the starts, even if they omit the original start. */
    public static List<Cycle> discover(Collection<Long> starts, LongFunction<List<Cycle>> findCycles) {
        Set<Long> searched = new HashSet<>();
        Set<Long> wave = new TreeSet<>(starts);
        List<Cycle> discovered = new ArrayList<>();
        while (!wave.isEmpty() && searched.size() < MAX_STARTS) {
            Set<Long> neighbors = new TreeSet<>();
            for (long start : wave) {
                if (searched.size() >= MAX_STARTS) break;
                searched.add(start);
                for (Cycle cycle : findCycles.apply(start)) {
                    discovered.add(cycle);
                    neighbors.addAll(cycle.itemIds());
                }
            }
            neighbors.removeAll(searched);
            wave = neighbors;
        }
        return discovered;
    }

    public static Selection select(Collection<Cycle> cycles) {
        Map<List<Long>, Cycle> unique = new HashMap<>();
        for (Cycle cycle : cycles) {
            unique.merge(cycle.itemIds(), cycle,
                    (a, b) -> compareWishes(rankedWishes(a.links()), rankedWishes(b.links())) <= 0 ? a : b);
        }
        List<Cycle> ordered = unique.values().stream().sorted(
                Comparator.<Cycle>comparingInt(c -> c.links().size()).reversed()
                        .thenComparing((a, b) -> compareWishes(rankedWishes(a.links()), rankedWishes(b.links())))
                        .thenComparing(CYCLE_ORDER)).toList();

        int limit = ordered.size() <= EXACT_CANDIDATES ? Integer.MAX_VALUE : MAX_SEARCH_STATES;
        Search search = new Search(ordered, limit);
        search.visit(0, new BitSet(), new BitSet(), new BitSet(), new ArrayList<>());
        return new Selection(search.best, search.visited, search.exhaustive);
    }

    private static List<Link> rankedWishes(List<Link> links) {
        return links.stream().sorted(WISH_PRIORITY).toList();
    }

    private static int compareWishes(List<Link> a, List<Link> b) {
        // Both explicit wish types have the same standing. Prefer the better
        // wish at the first differing position, then more satisfied wishes.
        return compareLists(a, b, WISH_PRIORITY, true);
    }

    private static <T> int compareLists(List<T> a, List<T> b, Comparator<T> order, boolean longerFirst) {
        for (int i = 0; i < Math.min(a.size(), b.size()); i++) {
            int compared = order.compare(a.get(i), b.get(i));
            if (compared != 0) return compared;
        }
        return longerFirst ? Integer.compare(b.size(), a.size()) : Integer.compare(a.size(), b.size());
    }

    private record IndexedCycle(Cycle cycle, BitSet items, BitSet owners, BitSet wishes) {}

    private static final class Search {
        private final List<IndexedCycle> candidates = new ArrayList<>();
        private final BitSet[] remainingOwners;
        private final int limit;
        private List<Cycle> best = List.of();
        private int bestOwnerCount;
        private BitSet bestWishes = new BitSet();
        private int visited;
        private boolean exhaustive = true;

        Search(List<Cycle> cycles, int limit) {
            this.limit = limit;
            Map<Long, Integer> itemIndexes = new HashMap<>();
            Map<Integer, Integer> ownerIndexes = new HashMap<>();
            Map<Link, Integer> wishIndexes = new TreeMap<>(WISH_PRIORITY);
            cycles.stream().flatMap(c -> c.links().stream()).sorted(WISH_PRIORITY)
                    .forEach(wish -> wishIndexes.putIfAbsent(wish, wishIndexes.size()));
            for (Cycle cycle : cycles) {
                BitSet items = new BitSet();
                BitSet owners = new BitSet();
                BitSet wishes = new BitSet();
                for (Link link : cycle.links()) {
                    items.set(itemIndexes.computeIfAbsent(link.itemId(), id -> itemIndexes.size()));
                    owners.set(ownerIndexes.computeIfAbsent(link.ownerId(), id -> ownerIndexes.size()));
                    wishes.set(wishIndexes.get(link));
                }
                candidates.add(new IndexedCycle(cycle, items, owners, wishes));
            }
            remainingOwners = new BitSet[cycles.size() + 1];
            remainingOwners[cycles.size()] = new BitSet();
            for (int i = cycles.size() - 1; i >= 0; i--) {
                remainingOwners[i] = union(remainingOwners[i + 1], candidates.get(i).owners());
            }
        }

        void visit(int index, BitSet items, BitSet owners, BitSet wishes, List<Cycle> selected) {
            if (visited >= limit) {
                exhaustive = false;
                return;
            }
            visited++;
            // Even with all remaining owners, this branch cannot beat the
            // current selection. Equality still requires comparing priorities.
            if (union(owners, remainingOwners[index]).cardinality() < bestOwnerCount) return;
            if (index == candidates.size()) {
                consider(selected, owners.cardinality(), wishes);
                return;
            }
            IndexedCycle candidate = candidates.get(index);
            if (!items.intersects(candidate.items())) {
                selected.add(candidate.cycle());
                visit(index + 1, union(items, candidate.items()), union(owners, candidate.owners()),
                        union(wishes, candidate.wishes()), selected);
                selected.remove(selected.size() - 1);
            }
            if (exhaustive) visit(index + 1, items, owners, wishes, selected);
        }

        private void consider(List<Cycle> selected, int ownerCount, BitSet wishes) {
            if (ownerCount < bestOwnerCount) return;
            int rank = ownerCount == bestOwnerCount ? compareWishRanks(wishes, bestWishes) : -1;
            if (rank > 0) return;
            List<Cycle> stable = selected.stream().sorted(CYCLE_ORDER).toList();
            if (rank == 0 && compareLists(stable, best, CYCLE_ORDER, false) >= 0) return;
            best = stable;
            bestOwnerCount = ownerCount;
            bestWishes = wishes;
        }

        private static int compareWishRanks(BitSet a, BitSet b) {
            // Every wish belongs to one offered item. A disjoint selection
            // contains a wish at most once, so the first differing rank bit
            // gives the sorted-list comparison (including a longer prefix).
            BitSet difference = (BitSet) a.clone();
            difference.xor(b);
            int rank = difference.nextSetBit(0);
            if (rank == -1) return 0;
            return a.get(rank) ? -1 : 1;
        }

        private static BitSet union(BitSet a, BitSet b) {
            BitSet result = (BitSet) a.clone();
            result.or(b);
            return result;
        }
    }
}
