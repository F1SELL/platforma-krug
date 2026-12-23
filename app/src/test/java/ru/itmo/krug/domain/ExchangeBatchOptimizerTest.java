package ru.itmo.krug.domain;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.Set;
import org.junit.jupiter.api.Test;
import ru.itmo.krug.domain.ExchangeBatchOptimizer.Cycle;
import ru.itmo.krug.domain.ExchangeBatchOptimizer.Link;

class ExchangeBatchOptimizerTest {
    @Test
    void discoversAlternativesOutsideStartsAndSelectsThreePlusTwo() {
        Cycle ab = cycle(1, 2);
        Cycle acd = cycle(1, 3, 4);
        Cycle be = cycle(2, 5);
        Map<Long, List<Cycle>> paths = Map.of(1L, List.of(ab, acd), 2L, List.of(ab, be));
        List<Long> searched = new ArrayList<>();
        List<Cycle> candidates = ExchangeBatchOptimizer.discover(List.of(1L), start -> {
            searched.add(start);
            return paths.getOrDefault(start, List.of());
        });

        assertEquals(List.of(1L, 2L, 3L, 4L, 5L), searched);
        assertEquals(List.of(acd, be), ExchangeBatchOptimizer.select(candidates).cycles());
    }

    @Test
    void maximizesDistinctOwnersEvenWhenMoreItemsCanBeReserved() {
        Cycle abc = new Cycle(List.of(link(1, 1, 1), link(2, 2, 2), link(3, 3, 3)));
        Cycle def = new Cycle(List.of(link(4, 1, 4), link(5, 2, 5), link(6, 3, 6)));
        Cycle bdgh = new Cycle(List.of(link(2, 2, 2), link(4, 1, 4), link(7, 4, 7), link(8, 5, 8)));

        assertEquals(List.of(bdgh), ExchangeBatchOptimizer.select(List.of(abc, def, bdgh)).cycles());
        // Two items of the same owner may still take part in separate cycles.
        assertEquals(List.of(abc, def), ExchangeBatchOptimizer.select(List.of(abc, def)).cycles());
    }

    @Test
    void comparesCategoryAndExactWishesByConditionThenAgeThenId() {
        // The metadata contains the actual chosen wish for each directed edge.
        // A category-based interest and a targeted interest have identical standing.
        Cycle category = new Cycle(List.of(link(1, 1, 90, 20, true), link(2, 2, 2, 10, false)));
        Cycle exact = new Cycle(List.of(link(1, 1, 1, 1, false), link(3, 3, 3, 1, false)));
        assertEquals(List.of(category), ExchangeBatchOptimizer.select(List.of(exact, category)).cycles());

        Cycle olderExact = new Cycle(List.of(link(1, 1, 99, 19, true), link(3, 3, 3, 1, false)));
        assertEquals(List.of(olderExact), ExchangeBatchOptimizer.select(List.of(category, olderExact)).cycles());

        Cycle equalAgeLowerId = new Cycle(List.of(link(1, 1, 89, 20, true), link(3, 3, 3, 1, false)));
        assertEquals(List.of(equalAgeLowerId), ExchangeBatchOptimizer.select(List.of(category, equalAgeLowerId)).cycles());
    }

    @Test
    void comparesOrderedWishesAcrossEntireSelection() {
        // Both combinations cover four owners. Their best wish is the same;
        // the next best wish decides the winner, regardless of cycle order.
        Cycle ab = new Cycle(List.of(link(1, 1, 1), link(2, 2, 5)));
        Cycle cd = new Cycle(List.of(link(3, 3, 4), link(4, 4, 6)));
        Cycle ac = new Cycle(List.of(link(1, 1, 1), link(3, 3, 2)));
        Cycle bd = new Cycle(List.of(link(2, 2, 7), link(4, 4, 8)));
        assertEquals(List.of(ac, bd), ExchangeBatchOptimizer.select(List.of(cd, ab, bd, ac)).cycles());
    }

    @Test
    void deduplicatesRotationsWhileKeepingWishesAlignedAndDirectionDistinct() {
        Cycle forward = cycle(1, 2, 3);
        Cycle rotation = cycle(2, 3, 1);
        Cycle reverse = cycle(1, 3, 2);

        assertEquals(forward, rotation);
        assertEquals(List.of(1L, 2L, 3L), rotation.itemIds());
        assertEquals(List.of(1L, 2L, 3L), rotation.wishIds());
        assertFalse(forward.equals(reverse));
        assertEquals(List.of(forward), ExchangeBatchOptimizer.select(List.of(reverse, rotation, forward)).cycles());

        Cycle alternative = new Cycle(List.of(link(2, 2, 5, 1, true), link(3, 3, 3), link(1, 1, 1)));
        assertEquals(List.of(alternative), ExchangeBatchOptimizer.select(List.of(rotation, alternative)).cycles());
        assertEquals(List.of(1L, 5L, 3L), alternative.wishIds());
    }

    @Test
    void discoveryIsDeterministicAndBounded() {
        List<Long> forward = new ArrayList<>();
        List<Long> reverse = new ArrayList<>();
        List<Cycle> a = ExchangeBatchOptimizer.discover(List.of(1L, 2L), start -> {
            forward.add(start);
            return List.of(cycle(start, start + 2), cycle(start, start + 3));
        });
        List<Cycle> b = ExchangeBatchOptimizer.discover(List.of(2L, 1L), start -> {
            reverse.add(start);
            return List.of(cycle(start, start + 3), cycle(start, start + 2));
        });
        assertEquals(ExchangeBatchOptimizer.MAX_STARTS, forward.size());
        assertEquals(forward, reverse);
        assertEquals(new HashSet<>(a), new HashSet<>(b));
    }

    @Test
    void boundedSearchReturnsBestVisitedSelectionWithStableOrder() {
        List<Cycle> candidates = new ArrayList<>();
        // Every nonempty subset covers the same two owners, so the owner
        // upper bound cannot prune most branches of the search tree.
        for (int i = 0; i < ExchangeBatchOptimizer.EXACT_CANDIDATES + 1; i++) {
            candidates.add(new Cycle(List.of(link(2L * i + 1, 1, 2L * i + 1),
                    link(2L * i + 2, 2, 2L * i + 2))));
        }
        var small = ExchangeBatchOptimizer.select(candidates.subList(0, ExchangeBatchOptimizer.EXACT_CANDIDATES));
        assertTrue(small.exhaustive());
        assertTrue(small.visitedStates() > ExchangeBatchOptimizer.MAX_SEARCH_STATES);
        assertEquals(candidates.subList(0, ExchangeBatchOptimizer.EXACT_CANDIDATES), small.cycles());

        var result = ExchangeBatchOptimizer.select(candidates);
        assertEquals(ExchangeBatchOptimizer.MAX_SEARCH_STATES, result.visitedStates());
        assertFalse(result.exhaustive());
        assertEquals(candidates, result.cycles());
        Collections.shuffle(candidates, new Random(11));
        assertEquals(result, ExchangeBatchOptimizer.select(candidates));
    }

    @Test
    void exactSearchAgreesWithIndependentEnumeration() {
        Random random = new Random(37);
        for (int trial = 0; trial < 80; trial++) {
            List<Cycle> candidates = new ArrayList<>();
            Set<List<Long>> seen = new HashSet<>();
            while (candidates.size() < 9) {
                List<Link> links = new ArrayList<>();
                Set<Integer> owners = new HashSet<>();
                int size = 2 + random.nextInt(3);
                while (links.size() < size) {
                    long item = random.nextInt(10) + 1L;
                    int owner = (int) (item % 5);
                    if (owners.add(owner)) {
                        links.add(link(item, owner, 500L * trial + 10L * candidates.size() + links.size(),
                                random.nextInt(10), random.nextBoolean()));
                    }
                }
                Cycle cycle = new Cycle(links);
                if (seen.add(cycle.itemIds())) candidates.add(cycle);
            }
            var result = ExchangeBatchOptimizer.select(candidates);
            assertTrue(result.exhaustive());
            assertEquals(new HashSet<>(bruteForce(candidates)), new HashSet<>(result.cycles()), "trial " + trial);
            Collections.shuffle(candidates, random);
            assertEquals(result, ExchangeBatchOptimizer.select(candidates));
        }
    }

    private static List<Cycle> bruteForce(List<Cycle> candidates) {
        List<Cycle> best = List.of();
        for (int subset = 1; subset < (1 << candidates.size()); subset++) {
            Set<Long> items = new HashSet<>();
            List<Cycle> chosen = new ArrayList<>();
            boolean disjoint = true;
            for (int i = 0; i < candidates.size(); i++) {
                if ((subset & (1 << i)) == 0) continue;
                Cycle cycle = candidates.get(i);
                for (long item : cycle.itemIds()) disjoint &= items.add(item);
                chosen.add(cycle);
            }
            if (disjoint && compareCoverageAndWishes(chosen, best) > 0) best = chosen;
        }
        return best;
    }

    private static int compareCoverageAndWishes(List<Cycle> a, List<Cycle> b) {
        long ownersA = a.stream().flatMap(c -> c.links().stream()).map(Link::ownerId).distinct().count();
        long ownersB = b.stream().flatMap(c -> c.links().stream()).map(Link::ownerId).distinct().count();
        if (ownersA != ownersB) return Long.compare(ownersA, ownersB);
        // Wishes are unique in this random sample, so score equality also
        // implies equality of the selected cycles.
        Comparator<Link> priority = Comparator.comparing(Link::conditionMatches).reversed()
                .thenComparing(Link::wishCreatedAt).thenComparingLong(Link::wishId);
        List<Link> wishesA = a.stream().flatMap(c -> c.links().stream()).sorted(priority).toList();
        List<Link> wishesB = b.stream().flatMap(c -> c.links().stream()).sorted(priority).toList();
        for (int i = 0; i < Math.min(wishesA.size(), wishesB.size()); i++) {
            int cmp = priority.compare(wishesA.get(i), wishesB.get(i));
            if (cmp != 0) return -cmp;
        }
        return Integer.compare(wishesA.size(), wishesB.size());
    }

    private static Link link(long item, int owner, long wish) {
        return link(item, owner, wish, 0, false);
    }

    private static Link link(long item, int owner, long wish, long seconds, boolean conditionMatches) {
        return new Link(item, owner, wish, Instant.ofEpochSecond(seconds), conditionMatches);
    }

    private static Cycle cycle(long... items) {
        List<Link> links = new ArrayList<>();
        for (long item : items) links.add(link(item, (int) item, item));
        return new Cycle(links);
    }
}
