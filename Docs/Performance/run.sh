#!/bin/bash
# Run from the app project root. See README.md for fixture and simulator setup.
set -euo pipefail
: "${PERF_ROOT:?Set PERF_ROOT to an isolated scratch directory}"
: "${PERF_SIM:?Set PERF_SIM to an isolated simulator UDID}"
variant=${1:-}
case "$variant" in
    base) project="$PERF_ROOT/base/EhPanda.xcodeproj"; dd="$PERF_ROOT/ddbase"
          flags=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PERF_BASELINE');;
    new) project="EhPanda.xcodeproj"; dd="$PERF_ROOT/ddnew"; flags=();;
    *) echo "Expected base or new, then build, test or measure, then optional XCTest classes." >&2; exit 2;;
esac
action=${2:?Expected build, test, measure or restart}
shift 2
destination=(-destination "platform=iOS Simulator,id=$PERF_SIM" -parallel-testing-enabled NO)
case "$action" in
    build)
        exec xcodebuild -project "$project" -scheme EhPanda -configuration Release \
            "${destination[@]}" -derivedDataPath "$dd" -clonedSourcePackagesDirPath "$PERF_ROOT/Packages" \
            -disableAutomaticPackageResolution -skipPackageUpdates ENABLE_TESTABILITY=YES \
            ${flags[@]+"${flags[@]}"} build-for-testing
        ;;
    test|measure) ;;
    restart)
        if [[ $variant != new || $# != 0 ]]; then
            echo "Use new restart on an empty, dedicated simulator." >&2
            exit 2
        fi
        ;;
    *) echo "Invalid action: $action" >&2; exit 2;;
esac
products="$dd/Build/Products"
run=""
for candidate in "$products"/EhPanda_iphonesimulator*.xctestrun; do
    if [[ -f $candidate && ( -z $run || $candidate -nt $run ) ]]; then run=$candidate; fi
done
if [[ -z $run ]]; then
    echo "Build first with the same Xcode/SDK in this scratch directory." >&2
    exit 1
fi
tests=()
if [[ $action == restart ]]; then
    plutil -replace EhPandaTests.EnvironmentVariables.EH_INDEX_RESTART -string 1 -o "$products/Restart.xctestrun" "$run"
    run="$products/Restart.xctestrun"
    tests+=("-only-testing:EhPandaTests/PerfDownloadsTests/testFreshManagerRecoversMissingPageSourcesBeforeResume")
elif [[ $action == measure ]]; then
    if (( $# == 0 )); then
        echo "Specify benchmark classes, e.g. PerfShelfTests PerfGridTests." >&2
        exit 2
    fi
    plutil -replace EhPandaTests.EnvironmentVariables.EH_PERF -string 1 -o "$products/Metrics.xctestrun" "$run"
    run="$products/Metrics.xctestrun"
    for name in "$@"; do
        if [[ $name == PerfReaderCollectionTests/testPacedPageBenchmark ||
              $variant == new && ( $name == PerfLibraryTests/testGroupStripBenchmark ||
                                    $name == PerfReaderCollectionTests/testVerticalPagingStress ||
                                    $name == PerfReaderCollectionTests/testVerticalPagingAlternateCadence ||
                                    $name == PerfReaderCollectionTests/testVerticalPagingShiftedTrace ||
                                    $name == PerfReaderCollectionTests/testLocalLookaheadCost ) ]]; then
            tests+=("-only-testing:EhPandaTests/$name")
            continue
        fi
        tests+=("-only-testing:EhPandaTests/$name/testBenchmark")
        if [[ $name == PerfDownloadsTests ]]; then
            tests+=("-only-testing:EhPandaTests/$name/testInterruptedManifestAndOperationWithoutLibrarySubscriber")
            tests+=("-only-testing:EhPandaTests/$name/testManifestBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testPublicationBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testLibraryIndexBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testLibraryStartupBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testItemObservationBenchmark")
            if [[ $variant == new ]]; then
                tests+=("-only-testing:EhPandaTests/$name/testItemSubscriptionLifecycle")
            fi
            tests+=("-only-testing:EhPandaTests/$name/testReaderSnapshotBenchmark")
        elif [[ $name == PerfGridTests ]]; then
            tests+=("-only-testing:EhPandaTests/$name/testUnchangedGridUpdateBenchmark")
        elif [[ $name == PerfLibraryTests ]]; then
            tests+=("-only-testing:EhPandaTests/$name/testHomeProjectionBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testHomeMountBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testHomeLocalCoverBenchmark")
            if [[ $variant == new ]]; then
                tests+=("-only-testing:EhPandaTests/PerfShelfTests/testShelfSnapshotBenchmark")
            fi
        elif [[ $name == PerfReaderPixelsTests ]]; then
            tests+=("-only-testing:EhPandaTests/$name/testManagerBenchmark")
        elif [[ $name == PerfReaderCollectionTests ]]; then
            tests+=("-only-testing:EhPandaTests/$name/testLargePageBenchmark")
            if [[ $variant == new ]]; then
                tests+=("-only-testing:EhPandaTests/$name/testPacedPageBenchmark")
            fi
        elif [[ $name == PerfDatabaseTests ]]; then
            tests+=("-only-testing:EhPandaTests/$name/testHistoryBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testHistoryMountBenchmark")
        elif [[ $name == PerfTagsTests ]]; then
            tests+=("-only-testing:EhPandaTests/$name/testLayoutBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testMenuScrollBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testRelayoutBenchmark")
        elif [[ $name == PerfReadingTests ]]; then
            tests+=("-only-testing:EhPandaTests/$name/testDatabaseReadingBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testMetadataBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testReadingBadgeBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testDownloadSnapshotBenchmark")
            tests+=("-only-testing:EhPandaTests/$name/testDownloadBadgeBenchmark")
        fi
    done
else
    for name in "$@"; do tests+=("-only-testing:EhPandaTests/$name"); done
fi
exec xcodebuild test-without-building -xctestrun "$run" "${destination[@]}" ${tests[@]+"${tests[@]}"}
