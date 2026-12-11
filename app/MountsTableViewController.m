//
//  MountsTableViewController.m
//  iSH
//

#import "MountsTableViewController.h"
#import "UIViewController+Extras.h"
#import "iOSFS.h"
#include "kernel/errno.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSError *MountError(int err) {
    NSString *reason;
    switch (err) {
        case _EPERM:
            reason = @"iOS a refusé l’accès à ce dossier. Réessaie en le choisissant à nouveau depuis +.";
            break;
        case _EINVAL:
            reason = @"Le chemin doit être un chemin absolu, par exemple /mnt/dossier.";
            break;
        case _EEXIST:
            reason = @"Quelque chose est déjà monté à ce chemin.";
            break;
        case _EBUSY:
            reason = @"Ce dossier est encore utilisé : un programme y a un fichier ouvert ou s’y trouve.";
            break;
        case _EACCES:
            reason = @"Le dossier n’est pas accessible en écriture.";
            break;
        default:
            reason = [NSString stringWithFormat:@"Erreur %d.", err];
            break;
    }
    return [NSError errorWithDomain:@"iSH" code:err userInfo:@{NSLocalizedDescriptionKey: reason}];
}

@interface MountsTableViewController () <UIDocumentPickerDelegate>

@property (nonatomic) NSArray<NSDictionary<NSString *, id> *> *mounts;

@end

@implementation MountsTableViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Dossiers iOS";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                          target:self
                                                                                          action:@selector(addMount:)];
    [self reload];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reload];
}

- (void)reload {
    self.mounts = iosfs_mount_list();
    [self.tableView reloadData];
}

- (void)showError:(NSError *)error title:(NSString *)title {
    if (error != nil)
        [self presentError:error title:title];
}

#pragma mark - Adding

- (void)addMount:(id)sender {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]
                                                                                                          asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (url == nil)
        return;
    NSString *folderName = url.lastPathComponent;
    if (folderName.length == 0)
        folderName = @"dossier";
    // The picker dismisses itself before calling us, and dismissing "ourselves"
    // here would take the whole settings sheet down with it (UIKit forwards the
    // dismissal to our presenter). Just wait a run loop turn so the picker is
    // gone, then present the alert.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf askForMountPointForURL:url folderName:folderName];
    });
}

- (void)askForMountPointForURL:(NSURL *)url folderName:(NSString *)folderName {
    // Nothing to attach the alert to if we were dismissed while the picker was up.
    if (self.view.window == nil)
        return;
    NSString *suggested = [@"/mnt" stringByAppendingPathComponent:[folderName stringByReplacingOccurrencesOfString:@"/"
                                                                                                       withString:@"-"]];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Monter un dossier"
                                                                   message:[NSString stringWithFormat:@"Où veux-tu retrouver « %@ » dans iSH ?", folderName]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = suggested;
        field.placeholder = @"/mnt/dossier";
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeAlways;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Monter" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *point = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        int err = iosfs_add_mount(url, point, NO);
        if (err < 0)
            [weakSelf showError:MountError(err) title:@"Montage impossible"];
        [weakSelf reload];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Listing

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.mounts.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary<NSString *, id> *mount = self.mounts[indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = mount[@"point"];
    NSString *url = mount[@"url"];
    cell.detailTextLabel.text = url.length > 0 ? url : @"dossier introuvable";
    cell.detailTextLabel.textColor = url.length > 0 ? UIColor.secondaryLabelColor : UIColor.systemRedColor;
    if ([mount[@"unsafe"] boolValue]) {
        UILabel *badge = [[UILabel alloc] initWithFrame:CGRectZero];
        badge.text = @"lecture/écriture";
        badge.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        badge.textColor = UIColor.secondaryLabelColor;
        [badge sizeToFit];
        cell.accessoryView = badge;
    }
    return cell;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.mounts.count == 0) {
        return @"Aucun dossier n’est monté. Touche + pour choisir un dossier de l’app Fichiers et le faire apparaître dans iSH.";
    }
    return @"Ces dossiers sont remontés à chaque démarrage d’iSH. Tape une ligne pour changer les droits d’accès ou démonter.";
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary<NSString *, id> *mount = self.mounts[indexPath.row];
    NSString *point = mount[@"point"];
    BOOL readWrite = [mount[@"unsafe"] boolValue];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:point
                                                                   message:mount[@"url"]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:(readWrite ? @"Accès en lecture seule" : @"Accès en lecture/écriture")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        int err = iosfs_set_mount_unsafe(point, !readWrite);
        if (err < 0)
            [weakSelf showError:MountError(err) title:@"Changement impossible"];
        [weakSelf reload];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Démonter et oublier"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        int err = iosfs_remove_mount(point);
        if (err < 0)
            [weakSelf showError:MountError(err) title:@"Démontage impossible"];
        [weakSelf reload];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Annuler" style:UIAlertActionStyleCancel handler:nil]];

    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    sheet.popoverPresentationController.sourceView = cell;
    sheet.popoverPresentationController.sourceRect = cell.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

@end
