# Publishing Hansom

In the release pull request, add a section for the version to `CHANGELOG.md`, like those before it, with full links. It becomes the notes of the GitHub release.

On the signing Mac, run `cargo test --locked` in `harness`: CI runs those tests on Linux. Then finish the production build, Apple notarization and Sparkle upgrade test. Keep the installer and feed in the package's assets directory and the build and upgrade receipts in its evidence directory. Fetch the exact approved release PR commit into the checkout.

    python3 tools/release/stage.py --s3 "$HANSOM_RELEASE_S3" --version "$VERSION" --pr "$PR" --head "$HEAD_SHA" --package "$PACKAGE"

To use other notes, add `--notes FILE`.

Use the private S3 staging prefix that the Mac can write and SageMaker can read and clean up. The Mac uploads the verified files, writes the manifest last, and prints the publish command. Run that command once in the maintainer checkout in SageMaker, using its authenticated GitHub CLI. Run the scripts from a trusted checkout. Share the command through the normal maintainer channel.

Between the build and the release, only `README.md`, `CHANGELOG.md` and `app/Tests` can change: none of them goes into the app. Anything else needs a new build.

The publisher checks the approved PR head, waits for the protected CI checks, squash-merges, verifies the resulting tree, and uploads the installer and updater feed to a draft release. It verifies GitHub's asset digests before publishing. If a job fails only because GitHub had no runner for it, with no step run, it is started again, up to three attempts in all. A build or test failure stops publication.

After an interruption, run the same command again from the same SageMaker home directory. It continues where it stopped, replaces an upload that was cut off, and removes the staged files once the release is verified. It changes nothing when the source, tag, draft or staged files differ from what was approved: read the error before you continue.

CI tests these scripts. To run the tests yourself, use `python3 -m unittest` in this directory.
