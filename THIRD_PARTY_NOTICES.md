# Third-party notices

## Anarlog

Dayflow's meeting insights adapt code, prompts and templates from
[Anarlog](https://github.com/fastrepl/anarlog), used under the MIT License.
Only Anarlog's MIT-licensed community code is used; nothing from its
`enterprise/` directory.

| Anarlog source | Dayflow file |
|---|---|
| `crates/template-app/assets/enhance.system.md.jinja`, `enhance.user.md.jinja`, `enhance.format.md.jinja`, `_macros.jinja`, `title.system.md.jinja`, `title.user.md.jinja`, `crates/template-app/src/enhance.rs` | `Dayflow/Dayflow/Core/Meetings/MeetingSummaryPrompt.swift` |
| `crates/db-app/migrations/20260524000000_default_templates.sql` | `Dayflow/Dayflow/Core/Meetings/MeetingTemplates.swift` |
| `crates/agent-access/src/lib.rs` (`MeetingExport::to_markdown`) | `Dayflow/Dayflow/Core/Meetings/Meeting.swift` (`MeetingMarkdownExport`) |
| `crates/owhisper-client/src/adapter/openai/batch.rs`, `crates/owhisper-client/src/adapter/openai_compatible_batch.rs`, `crates/openai-transcription/src/batch/{request,response,model}.rs` | `Dayflow/Dayflow/Core/MeetingAudio/MeetingSpeechToText.swift` |
| `crates/db-app/src/session_audio_ops.rs` (recording ownership and confirmed unlink), `crates/db-app/src/session_purge.rs` (meeting-owned content deletion) | `Dayflow/Dayflow/Core/MeetingAudio/MeetingRecording.swift` (Swift local-file lifecycle adaptation) |

Dayflow uses Anarlog's **Forever** recording-retention behavior: recordings
belong to their meeting, remain available after transcription failures, and
are removed only with explicit meeting deletion. The user can choose not to
retain new recordings. This adapts the community lifecycle to Dayflow's
compressed, separate microphone/system tracks and JSON store; it does not
port Anarlog's cloud-sync, replica, or retention-period machinery.

```
MIT License

Copyright (c) 2023-present Fastrepl, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
