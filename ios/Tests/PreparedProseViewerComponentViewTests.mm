#import <XCTest/XCTest.h>

#import "../Viewer/Fabric/PREPPreparedProseViewerComponentView.h"
#import "PreparedProseViewerFabricEventHarness.h"
#import <react/renderer/components/ReactNativeProseEditorSpec/Props.h>

using namespace facebook::react;

static NSString *const TagNodeType = @"tag";
static NSString *const TagNodeText = @"xy";
static NSString *const TagAttrsJSON = @"{\"id\":7}";
static const double TagDocPos = 3;
static const int64_t PressSurfaceID = 18101;
static const int64_t PressComponentTag = 18102;
static const uint64_t PressLeaseHandle = 18103;
static const CGFloat PressViewerWidth = 320;
static const CGFloat PressViewerScale = 2;
static NSString *const TagDocumentJSON =
    @"{\"type\":\"doc\",\"content\":[{\"type\":\"paragraph\",\"content\":["
    @"{\"type\":\"text\",\"text\":\"ab\"},"
    @"{\"type\":\"tag\",\"attrs\":{\"id\":7},\"content\":[{\"type\":\"text\",\"text\":\"xy\"}]},"
    @"{\"type\":\"text\",\"text\":\"cd\"}]}]}";
static NSString *const TagConfigJSON =
    @"{\"initialization\":{\"type\":\"localEmpty\"},\"schema\":{\"nodes\":["
    @"{\"name\":\"doc\",\"content\":\"block+\",\"role\":\"doc\"},"
    @"{\"name\":\"paragraph\",\"content\":\"inline*\",\"group\":\"block\",\"role\":\"textBlock\"},"
    @"{\"name\":\"text\",\"content\":\"\",\"group\":\"inline\",\"role\":\"text\"},"
    @"{\"name\":\"tag\",\"content\":\"inline*\",\"group\":\"inline\",\"role\":\"inline\",\"attrs\":{\"id\":{\"default\":null}}}"
    @"],\"marks\":[]}}";

@interface PreparedProseViewerComponentViewTests : XCTestCase
@end

@implementation PreparedProseViewerComponentViewTests

- (void)testPropUpdatesOnFreshAndRecycledViewer
{
    PREPPreparedProseViewerComponentView *view =
        [[PREPPreparedProseViewerComponentView alloc] initWithFrame:CGRectZero];
    // Prebuilt React Native binaries can compile out the constructor assertion.
    XCTAssertTrue(dynamic_cast<const PreparedProseViewerProps *>([view props].get()) != nullptr);
    auto firstProps = std::make_shared<PreparedProseViewerProps>();
    firstProps->opacity = 0.5;
    XCTAssertNoThrow([view updateProps:firstProps oldProps:nullptr]);
    XCTAssertEqualWithAccuracy(view.layer.opacity, 0.5, 0.001);

    auto nextProps = std::make_shared<PreparedProseViewerProps>();
    nextProps->opacity = 0.75;
    XCTAssertNoThrow([view updateProps:nextProps oldProps:firstProps]);
    XCTAssertEqualWithAccuracy(view.layer.opacity, 0.75, 0.001);

    [view prepareForRecycle];
    auto recycledProps = std::make_shared<PreparedProseViewerProps>();
    XCTAssertNoThrow([view updateProps:recycledProps oldProps:nullptr]);
    XCTAssertEqualWithAccuracy(view.layer.opacity, 1.0, 0.001);
}

- (void)testFabricEmitsOnPressInlineNode
{
    PREPPreparedProseViewerFabricEventHarness *harness =
        [[PREPPreparedProseViewerFabricEventHarness alloc] initWithSource:TagDocumentJSON
                                                               configJSON:TagConfigJSON
                                                                themeJSON:@""
                                                                surfaceID:PressSurfaceID
                                                              componentTag:PressComponentTag
                                                               leaseHandle:PressLeaseHandle
                                                                    width:PressViewerWidth
                                                                    scale:PressViewerScale];
    [harness setInlineNodeInteractionsEnabled:YES];
    UIView *drawing = harness.drawingView;
    NSMutableArray<NSString *> *labels = [NSMutableArray new];
    id nodeElement = nil;
    for (NSInteger index = 0; index < [drawing accessibilityElementCount]; index++) {
        id element = [drawing accessibilityElementAtIndex:index];
        NSString *label = [element accessibilityLabel] ?: @"";
        [labels addObject:label];
        if ([label isEqualToString:TagNodeText]) nodeElement = element;
    }
    XCTAssertNotNil(nodeElement, @"accessibility labels %@", labels);
    XCTAssertTrue([nodeElement accessibilityActivate], @"accessibility labels %@", labels);

    NSDictionary<NSString *, id> *event = harness.events.lastObject;
    XCTAssertEqual(harness.events.count, 1u, @"events %@", harness.events);
    XCTAssertEqualObjects(event[@"nodeType"], TagNodeType, @"%@", event);
    XCTAssertEqualObjects(event[@"docPos"], @(TagDocPos), @"%@", event);
    XCTAssertEqualObjects(event[@"text"], TagNodeText, @"%@", event);
    XCTAssertEqualObjects(event[@"attrsJson"], TagAttrsJSON, @"%@", event);
}

@end
