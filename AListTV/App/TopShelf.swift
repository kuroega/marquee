#if canImport(TVServices)
import TVServices
#endif

extension TopShelfWatchingStore {
    /// Saves `snapshot` and has the system reload the Top Shelf if it changed.
    func publish(_ snapshot: TopShelfWatchingSnapshot?) {
#if canImport(TVServices)
        if save(snapshot) { TVTopShelfContentProvider.topShelfContentDidChange() }
#else
        _ = save(snapshot)
#endif
    }
}
