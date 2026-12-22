import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/models/codex_models.dart';
import 'package:vibe_hub/services/attachment_drafts.dart';
import 'package:vibe_hub/services/draft_clipboard.dart';

void main() {
  test(
    'clipboard and destination drafts keep independent persistent attachments',
    () async {
      SharedPreferences.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync('vh-clipboard-');
      addTearDown(() => root.deleteSync(recursive: true));
      final attachments = AttachmentDrafts(root: root.path);
      final store = DraftClipboard(attachments: attachments);
      const file = PendingAttachment(
        kind: 'image',
        name: 'shot.png',
        mime: 'image/png',
        bytes: [1, 2, 3],
      );
      await attachments.save('source', [file]);
      await store.save(
        const DraftClip(text: 'draft', source: 'original', attachments: [file]),
      );
      await attachments.save('source', []);
      final reopened = DraftClipboard(
        attachments: AttachmentDrafts(root: root.path),
      );
      final clip = (await reopened.list()).single;
      expect(clip.text, 'draft');
      expect(clip.attachments.single.bytes, file.bytes);
      await attachments.save('target', clip.copyAttachments());
      await reopened.remove(clip.id);
      expect(await reopened.list(), isEmpty);
      expect((await attachments.load('target')).single.bytes, file.bytes);
    },
  );
}
