import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/billing_api.g.dart';
import 'package:aeroshrink/core/generated/media_engine_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_home_page.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/monetization/freemium_gate.dart';
import 'package:aeroshrink/features/monetization/lifetime_paywall_page.dart';
import 'package:aeroshrink/features/monetization/monetization_controller.dart';
import 'package:aeroshrink/features/shrink_flow/preset_page.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_billing_gateway.dart';
import '../bloat_radar/bloat_radar_commercial_flow_test.dart';

void main() {
  test('free batch allows 5 files and blocks 6', () {
    final allow = FreemiumGate.evaluateBatch(
      isLifetimeUnlocked: false,
      fileCount: 5,
      requestsOvernight: false,
    );
    final block = FreemiumGate.evaluateBatch(
      isLifetimeUnlocked: false,
      fileCount: 6,
      requestsOvernight: false,
    );
    expect(allow.allowed, isTrue);
    expect(block.allowed, isFalse);
    expect(block.reason, FreemiumBlockReason.batchLimit);
  });

  test('lifetime bypasses batch limit', () {
    final decision = FreemiumGate.evaluateBatch(
      isLifetimeUnlocked: true,
      fileCount: 40,
      requestsOvernight: true,
    );
    expect(decision.allowed, isTrue);
  });

  test('overnight is blocked for free users', () {
    final decision = FreemiumGate.evaluateBatch(
      isLifetimeUnlocked: false,
      fileCount: 1,
      requestsOvernight: true,
    );
    expect(decision.reason, FreemiumBlockReason.overnight);
  });

  test('preflight probe uses the largest file, not the sum', () {
    expect(FreemiumGate.maxSingleItemSizeBytes([10, 80, 25]), 80);
    expect(FreemiumGate.maxSingleItemSizeBytes(const <int>[]), 0);
  });

  test('bulk cleanup over 5 files requires lifetime', () {
    expect(
      FreemiumGate.bulkSelectionRequiresLifetime(
        isLifetimeUnlocked: false,
        matchingCount: 6,
      ),
      isTrue,
    );
    expect(
      FreemiumGate.bulkSelectionRequiresLifetime(
        isLifetimeUnlocked: true,
        matchingCount: 6,
      ),
      isFalse,
    );
  });

  test('offline refresh keeps a verified lifetime cache', () async {
    final gateway = FakeBillingGateway(
      entitlement: EntitlementSnapshot(
        isLifetimeUnlocked: true,
        state: BillingPurchaseState.purchased,
        purchaseEpochMs: 10,
        lastVerifiedSource: 'cache',
        isOfflineCache: true,
        errorCode: BillingErrorCode.none,
      ),
    );
    final controller = MonetizationController(gateway: gateway);
    await controller.initialize();
    expect(controller.isLifetimeUnlocked, isTrue);
    expect(controller.priceFromStore, isFalse);
    expect(
      controller.priceLine(const AeroShrinkStrings('en')),
      contains('pay once'),
    );
    controller.dispose();
  });

  test('store price is shown when the product query succeeds', () async {
    final gateway = FakeBillingGateway()
      ..product = BillingProductInfo(
        productId: FreemiumGate.lifetimeProductId,
        title: 'Lifetime',
        description: 'Once',
        formattedPrice: '₫199.000',
        currencyCode: 'VND',
      );
    final controller = MonetizationController(gateway: gateway);
    await controller.initialize();
    expect(controller.formattedPrice, '₫199.000');
    expect(controller.priceFromStore, isTrue);
    controller.dispose();
  });

  test('purchase and restore update entitlement without inventing a price', () async {
    final gateway = FakeBillingGateway();
    final controller = MonetizationController(gateway: gateway);
    await controller.purchase();
    expect(gateway.purchaseCalls, 1);
    gateway.entitlement = EntitlementSnapshot(
      isLifetimeUnlocked: true,
      state: BillingPurchaseState.restored,
      isOfflineCache: false,
      errorCode: BillingErrorCode.none,
    );
    await controller.restore();
    expect(gateway.restoreCalls, 1);
    expect(controller.isLifetimeUnlocked, isTrue);
    expect(controller.state, BillingPurchaseState.restored);
    controller.dispose();
  });

  test('pending purchase does not unlock a fresh account', () async {
    final gateway = FakeBillingGateway(
      entitlement: EntitlementSnapshot(
        isLifetimeUnlocked: false,
        state: BillingPurchaseState.pending,
        isOfflineCache: false,
        errorCode: BillingErrorCode.pending,
        errorMessage: 'pending',
      ),
    );
    final controller = MonetizationController(gateway: gateway);
    await controller.purchase();
    expect(controller.isLifetimeUnlocked, isFalse);
    expect(controller.state, BillingPurchaseState.pending);
    controller.dispose();
  });

  testWidgets('paywall shows fallback copy and restore button', (tester) async {
    final controller = fakeMonetization();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: aeroshrinkLocalizationDelegates,
        supportedLocales: const [Locale('en')],
        home: LifetimePaywallPage(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pay once, own forever — no subscriptions'), findsOneWidget);
    expect(find.text('Restore Purchases'), findsOneWidget);
    expect(find.textContaining('store is online'), findsOneWidget);
    await tester.tap(find.text('Restore Purchases'));
    await tester.pumpAndSettle();
    controller.dispose();
  });

  testWidgets('free overnight toggle opens the lifetime paywall', (tester) async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.authorized,
        headers: [header(id: 'a', sizeBytes: 1000)],
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    final repo = BatchQueueRepository(gateway: batch);
    final money = fakeMonetization();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: aeroshrinkLocalizationDelegates,
        supportedLocales: const [Locale('en')],
        home: BloatRadarHomePage(
          controller: controller,
          batchQueueRepository: repo,
          monetization: money,
        ),
      ),
    );
    await controller.initialize();
    await tester.pumpAndSettle();
    await tester.tap(find.text('1000 B'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Next: Preset'));
    await tester.pumpAndSettle();
    expect(find.byType(PresetPage), findsOneWidget);
    expect(find.text('Pro lock — tap to unlock Lifetime'), findsOneWidget);
    await tester.tap(find.text('Overnight Smart Shrink'));
    await tester.pumpAndSettle();
    expect(find.byType(LifetimePaywallPage), findsOneWidget);
    expect(batch.lastEnqueue, isNull);
    controller.dispose();
    scanner.dispose();
    repo.dispose();
    money.dispose();
  });

  testWidgets('cloud-only selection offers skip without a network wait', (tester) async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.authorized,
      headers: [
        header(id: 'local', sizeBytes: 2000),
        cloudHeader('cloud'),
      ],
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    final repo = BatchQueueRepository(gateway: batch);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: aeroshrinkLocalizationDelegates,
        supportedLocales: const [Locale('en')],
        home: BloatRadarHomePage(
          controller: controller,
          batchQueueRepository: repo,
          monetization: fakeMonetization(),
        ),
      ),
    );
    await controller.initialize();
    await tester.pumpAndSettle();
    expect(find.text('On Cloud'), findsOneWidget);
    controller.toggleSelection('local');
    controller.toggleSelection('cloud');
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Next: Preset'));
    await tester.pumpAndSettle();
    expect(find.text('Some files are still in the cloud'), findsOneWidget);
    await tester.tap(find.text('How to download to this device'));
    await tester.pumpAndSettle();
    expect(find.textContaining('does not download'), findsNothing);
    expect(
      find.textContaining('No network wait inside the app'),
      findsOneWidget,
    );
    expect(batch.lastEnqueue, isNull);
    controller.dispose();
    scanner.dispose();
    repo.dispose();
  });

  test('shrink preflight probes max item and blocks when storage is low', () async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.authorized,
      headers: [
        header(id: 'small', sizeBytes: 100),
        header(id: 'large', sizeBytes: 900),
      ],
    );
    final batch = RecordingBatchGateway();
    var probed = -1;
    final controller = BloatRadarController(
      scanner: scanner,
      batchQueue: batch,
      storagePreflight: (bytes) async {
        probed = bytes;
        return StorageCheckResult(
          hasEnoughSpace: false,
          availableBytes: 10,
          requiredBytes: 200 * 1024 * 1024,
        );
      },
    );
    await controller.initialize();
    controller.toggleSelection('small');
    controller.toggleSelection('large');
    expect(
      controller.shrinkSelected(),
      throwsA(isA<StoragePreflightBlocked>()),
    );
    expect(probed, 900);
    expect(batch.lastEnqueue, isNull);
    controller.dispose();
    scanner.dispose();
  });

  test('free bulk select of more than 5 files does not select them', () async {
    final headers = List<ScannedMediaHeader>.generate(
      6,
      (index) => header(id: 'f$index', sizeBytes: 60 * 1024 * 1024),
    );
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.authorized,
      headers: headers,
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    await controller.initialize();
    expect(
      controller.selectAllOver50MbInActiveBucket(),
      BulkSelectionResult.lifetimeRequired,
    );
    expect(controller.selectedCount, 0);
    controller.dispose();
    scanner.dispose();
  });

  test('skipping cloud files enqueues only local files', () async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.authorized,
      headers: [
        header(id: 'local', sizeBytes: 2000),
        cloudHeader('cloud'),
      ],
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    await controller.initialize();
    controller.toggleSelection('local');
    controller.toggleSelection('cloud');
    await controller.shrinkSelected(skipCloudOnly: true);
    expect(batch.lastEnqueue, isNotNull);
    expect(batch.lastEnqueue!.items, hasLength(1));
    expect(batch.lastEnqueue!.items.single.displayName, contains('local'));
    expect(batch.lastEnqueue!.trigger, BatchJobTrigger.manual);
    controller.dispose();
    scanner.dispose();
  });
}

ScannedMediaHeader header({
  required String id,
  int sizeBytes = 80 * 1024 * 1024,
}) {
  return ScannedMediaHeader(
    assetId: id,
    sourceUri: 'content://media/external/video/media/$id',
    displayName: '$id.mp4',
    kind: ScanMediaKind.video,
    sizeBytes: sizeBytes,
    width: 1920,
    height: 1080,
    durationMs: 20000,
    createdAtEpochMs: 1,
    isFavorite: false,
    isCloudOnly: false,
    sizeResolved: true,
    albumName: 'Camera',
    mimeType: 'video/mp4',
  );
}

ScannedMediaHeader cloudHeader(String id) {
  final base = header(id: id, sizeBytes: 0);
  return ScannedMediaHeader(
    assetId: base.assetId,
    sourceUri: base.sourceUri,
    displayName: base.displayName,
    kind: base.kind,
    sizeBytes: base.sizeBytes,
    width: base.width,
    height: base.height,
    durationMs: base.durationMs,
    createdAtEpochMs: base.createdAtEpochMs,
    isFavorite: base.isFavorite,
    isCloudOnly: true,
    sizeResolved: false,
    albumName: base.albumName,
    mimeType: base.mimeType,
  );
}
