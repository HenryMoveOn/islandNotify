#import <Preferences/PSListController.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>

static NSString * const INTestNotification = @"com.qweasdhxy.islandnotify/test";
static NSString * const INPrefsChanged = @"com.qweasdhxy.islandnotify/prefsChanged";

static void INPostPrefsChanged(void) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)INPrefsChanged, NULL, NULL, true);
}

@interface INRootListController : PSListController
- (void)presentEditorForSpecifier:(PSSpecifier *)specifier;
- (void)storeSliderValue:(NSNumber *)value specifier:(PSSpecifier *)specifier;
- (void)in_refreshCellForSpecifier:(PSSpecifier *)specifier;
@end

@interface PSListController (INTableSupport)
- (PSSpecifier *)specifierAtIndexPath:(NSIndexPath *)indexPath;
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath;
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath;
@end

@interface INValueSliderCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UIButton *valueButton;
@property (nonatomic, strong) PSSpecifier *inSpecifier;
@property (nonatomic, weak) INRootListController *inController;
+ (UITableViewCellStyle)cellStyle;
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier;
- (void)refreshValue;
@end

@implementation INValueSliderCell

+ (UITableViewCellStyle)cellStyle {
    return UITableViewCellStyleDefault;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)__unused style
               reuseIdentifier:(NSString *)reuseIdentifier
                     specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (!self) return nil;

    _inSpecifier = specifier;
    _inController = (INRootListController *)specifier.target;
    self.selectionStyle = UITableViewCellSelectionStyleNone;

    _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _titleLabel.text = specifier.name ?: @"设置";
    [self.contentView addSubview:_titleLabel];

    _valueButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _valueButton.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:15.0 weight:UIFontWeightRegular];
    _valueButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    _valueButton.accessibilityLabel = [NSString stringWithFormat:@"%@当前数值", _titleLabel.text];
    _valueButton.accessibilityHint = @"点按可手动输入数值";
    [_valueButton addTarget:self action:@selector(in_editValue:) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:_valueButton];

    _slider = [[UISlider alloc] initWithFrame:CGRectZero];
    _slider.minimumValue = [[specifier propertyForKey:@"min"] floatValue];
    _slider.maximumValue = [[specifier propertyForKey:@"max"] floatValue];
    _slider.accessibilityLabel = [NSString stringWithFormat:@"%@滑条", _titleLabel.text];
    [_slider addTarget:self action:@selector(in_sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(in_sliderEnded:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.contentView addSubview:_slider];

    [self refreshValue];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.contentView.bounds);
    CGFloat inset = 16.0;
    CGFloat valueWidth = 92.0;
    self.titleLabel.frame = CGRectMake(inset, 7.0, width - inset * 2.0 - valueWidth, 24.0);
    self.valueButton.frame = CGRectMake(width - inset - valueWidth, 5.0, valueWidth, 30.0);
    self.slider.frame = CGRectMake(inset, 35.0, width - inset * 2.0, 30.0);
}

- (NSString *)formattedValue:(double)number {
    NSString *key = [_inSpecifier propertyForKey:@"key"];
    if ([key isEqualToString:@"dismissDuration"]) {
        return [NSString stringWithFormat:@"%.1f 秒", number];
    }
    if ([key isEqualToString:@"customWidth"] || [key isEqualToString:@"customHeight"] ||
        [key isEqualToString:@"iconSize"] || [key isEqualToString:@"titleFontSize"] ||
        [key isEqualToString:@"bodyFontSize"] || [key isEqualToString:@"titleVerticalOffset"] ||
        [key isEqualToString:@"bodyVerticalOffset"] || [key isEqualToString:@"timeVerticalOffset"]) {
        return [NSString stringWithFormat:@"%.0f pt", number];
    }
    return (fabs(number - round(number)) < 0.000001)
        ? [NSString stringWithFormat:@"%.0f", number]
        : [NSString stringWithFormat:@"%.2f", number];
}

- (void)refreshValue {
    id value = [_inController readPreferenceValue:_inSpecifier];
    if (![value isKindOfClass:NSNumber.class]) value = [_inSpecifier propertyForKey:@"default"] ?: @0;
    double number = [value doubleValue];
    float minimum = [[_inSpecifier propertyForKey:@"min"] floatValue];
    float maximum = [[_inSpecifier propertyForKey:@"max"] floatValue];
    if (maximum <= minimum) maximum = minimum + 1.0f;
    _slider.minimumValue = minimum;
    _slider.maximumValue = maximum;
    _slider.value = MIN(MAX((float)number, minimum), maximum);

    NSString *formatted = [self formattedValue:number];
    [_valueButton setTitle:formatted forState:UIControlStateNormal];
    _valueButton.accessibilityValue = formatted;
    _slider.accessibilityValue = formatted;
}

- (void)in_editValue:(__unused UIButton *)sender {
    [_inController presentEditorForSpecifier:_inSpecifier];
}

- (void)in_sliderChanged:(UISlider *)sender {
    [_inController storeSliderValue:@(sender.value) specifier:_inSpecifier];
    [self refreshValue];
}

- (void)in_sliderEnded:(__unused UISlider *)sender {
    [_inController storeSliderValue:@(_slider.value) specifier:_inSpecifier];
}

- (void)setValue:(id)value {
    if ([value isKindOfClass:NSNumber.class]) {
        _slider.value = [value floatValue];
        [self refreshValue];
    }
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    _inSpecifier = specifier;
    _inController = (INRootListController *)specifier.target;
    _titleLabel.text = specifier.name ?: @"设置";
    [self refreshValue];
}

@end

@implementation INRootListController
- (NSArray *)specifiers {
    if (_specifiers == nil) _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    return _specifiers;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if (specifier.cellType == PSSliderCell) {
        INValueSliderCell *cell = [[INValueSliderCell alloc] initWithStyle:UITableViewCellStyleDefault
            reuseIdentifier:nil specifier:specifier];
        cell.inController = self;
        [cell refreshValue];
        return cell;
    }
    return [super tableView:tableView cellForRowAtIndexPath:indexPath];
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    if ([[specifier propertyForKey:@"inValueSlider"] boolValue]) return 78.0;
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
}

- (void)presentEditorForSpecifier:(PSSpecifier *)specifier {
    id current = [self readPreferenceValue:specifier] ?: [specifier propertyForKey:@"default"] ?: @0;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:specifier.name ?: @"输入数值"
        message:[NSString stringWithFormat:@"范围：%@ 至 %@", [specifier propertyForKey:@"min"], [specifier propertyForKey:@"max"]]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        field.text = [current description];
        field.accessibilityLabel = [NSString stringWithFormat:@"%@数值", specifier.name ?: @"设置"];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"设置" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSScanner *scanner = [NSScanner scannerWithString:text ?: @""];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        double number = 0;
        double minimum = [[specifier propertyForKey:@"min"] doubleValue];
        double maximum = [[specifier propertyForKey:@"max"] doubleValue];
        BOOL valid = text.length > 0 && [scanner scanDouble:&number] && scanner.isAtEnd && isfinite(number) && number >= minimum && number <= maximum;
        if (!valid) {
            UIAlertController *error = [UIAlertController alertControllerWithTitle:@"数值无效"
                message:[NSString stringWithFormat:@"请输入 %@ 至 %@ 之间的有限数值。", [specifier propertyForKey:@"min"], [specifier propertyForKey:@"max"]]
                preferredStyle:UIAlertControllerStyleAlert];
            [error addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:error animated:YES completion:nil];
            return;
        }
        [self storeSliderValue:@(number) specifier:specifier];
        [self in_refreshCellForSpecifier:specifier];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)storeSliderValue:(NSNumber *)value specifier:(PSSpecifier *)specifier {
    [self setPreferenceValue:value specifier:specifier];
    INPostPrefsChanged();
}

- (void)in_refreshCellForSpecifier:(PSSpecifier *)specifier {
    UITableView *table = (UITableView *)self.view;
    if (![table isKindOfClass:UITableView.class]) return;
    for (UITableViewCell *cell in table.visibleCells) {
        if (![cell isKindOfClass:[INValueSliderCell class]]) continue;
        INValueSliderCell *valueCell = (INValueSliderCell *)cell;
        if (valueCell.inSpecifier == specifier) [valueCell refreshValue];
    }
}

- (void)restoreSliderDefaults:(__unused id)sender {
    for (PSSpecifier *specifier in self.specifiers) {
        id key = [specifier propertyForKey:@"key"];
        id value = [specifier propertyForKey:@"default"];
        if ([key isKindOfClass:NSString.class] && value) [self setPreferenceValue:value specifier:specifier];
    }
    INPostPrefsChanged();
    UITableView *table = (UITableView *)self.view;
    for (UITableViewCell *cell in table.visibleCells) {
        if ([cell isKindOfClass:[INValueSliderCell class]]) [(INValueSliderCell *)cell refreshValue];
    }
}

- (void)sendTestNotification:(__unused id)sender {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)INTestNotification, NULL, NULL, true);
}
@end
