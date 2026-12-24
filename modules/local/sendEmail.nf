process SEND_EMAIL {
    executor 'local'

    input:
    val subject
    val body
    val to
    val attachments

    output:
    // We don't need this for caching, but it ensures that the file creation below succeeded.
    path 'email_status.txt'

    // `when` depracated. However, large attachments are crashing.
    // A failure here is producing an error that (possibly) triggers joins to fail and killing the workflow.
    // https://docs.seqera.io/nextflow/strict-syntax#process-when-section
    // For now adding lots of opt-outs including this `when`.
    // Will replace with something more comprehensive when possible. -kshakir 2026-10-12
    when:
        task.ext.when == null || task.ext.when

    exec:
    def maxAttempts = Math.max((task.ext.max_attempts ?: 3) as int, 1)
    def initialDelaySeconds = (task.ext.initial_delay_seconds ?: 30) as long
    def maxDelaySeconds = (task.ext.max_delay_seconds ?: 300) as long
    def multiplier = (task.ext.backoff_multiplier ?: 2) as double
    def maxAttachmentsSize = (task.ext.max_attachments_size ?: 25.MB * 0.9) as MemoryUnit
    def mail = mailWithAttachmentsOrList(subject, body, to, attachments, maxAttachmentsSize)
    if (mail.attach == null && attachments) {
        log.info("Attachments for email '${subject}' are about ${encodedAttachmentsSize(attachments)} encoded, over ${maxAttachmentsSize}. Listing them in the body instead.")
    }
    def result = sendMailWithRetry(
        mail,
        1, maxAttempts, initialDelaySeconds, maxDelaySeconds, multiplier
    )
    // Nextflow won't cache jobs without a work directory.
    // Make sure to write back to the work directory, especially in a bucket.
    // Bucket paths don't create empty directories automatically.
    // https://github.com/nextflow-io/nextflow/issues/6246#issuecomment-3558617569
    if (result.error == null) {
        def listed = (mail.attach == null && attachments) ? " with attachments listed in the body instead of attached (over ${maxAttachmentsSize})" : ""
        task.workDir.resolve('email_status.txt').text = "Sent '${subject}' to ${to}${listed} at ${new Date()} after ${result.attempts} attempt(s)\n"
    } else {
        def e = result.error as Exception
        def text = "Failed to send email after ${result.attempts} attempt(s). Subject: ${subject}\nBody: ${mail.body}\nTo: ${to}\nAttachments: ${attachments}"
        log.warn(text, e)
        text += "\n" + e.toString() + "\n"
        e.getStackTrace().each { stackTraceElement ->
            text += stackTraceElement.toString() + "\n"
        }
        task.workDir.resolve('email_status.txt').text = text
        if (task.ext.throw_on_error ?: false) {
            throw e
        }
    }

    stub:
    """
    echo "Stubbed sending '${subject}' to $to at ${new Date()}" > email_status.txt
    """
}

// Sends the mail, retrying on failure with exponential backoff (delay capped at maxDelaySeconds).
// Returns [attempts: n, error: null] on success, or [attempts: n, error: lastException] once maxAttempts is reached.
// The error is returned rather than thrown because Nextflow wraps exceptions thrown from functions in
// InvocationTargetException, which would hide the real cause in email_status.txt.
def sendMailWithRetry(Map mail, int attempt, int maxAttempts, long delaySeconds, long maxDelaySeconds, double multiplier) {
    try {
        sendMail(mail)
        return [attempts: attempt, error: null]
    } catch (Exception e) {
        if (attempt >= maxAttempts) {
            return [attempts: attempt, error: e]
        }
        log.warn("Failed to send email '${mail.subject}' to ${mail.to} (attempt ${attempt} of ${maxAttempts}): ${e}. Retrying in ${delaySeconds} s.")
        sleep(delaySeconds * 1000)
        def nextDelaySeconds = Math.min((delaySeconds * multiplier) as long, maxDelaySeconds)
        return sendMailWithRetry(mail, attempt + 1, maxAttempts, nextDelaySeconds, maxDelaySeconds, multiplier)
    }
}

// Returns the sendMail parameters. When the attachments together are over maxAttachmentsSize once encoded,
// `attach` is left out and a list of the attachments' locations is appended to the body instead.
def mailWithAttachmentsOrList(subject, body, to, attachments, MemoryUnit maxAttachmentsSize) {
    if (!attachments || encodedAttachmentsSize(attachments) <= maxAttachmentsSize) {
        return [subject: subject, body: body, to: to, attach: attachments]
    }
    // Like sendMail, read a File or Path body as text.
    def bodyText = body == null ? '' : (body instanceof CharSequence ? body.toString() : body.text)
    def listing = "The attachments total ${attachmentsSize(attachments)}, too large to attach (limit ${maxAttachmentsSize} encoded). They are at:\n" +
        attachmentItems(attachments).collect { item -> "- ${describeAttachment(item)}" }.join('\n')
    def separator = bodyText ? (bodyText.endsWith('\n') ? '\n' : '\n\n') : ''
    return [subject: subject, body: bodyText + separator + listing + '\n', to: to, attach: null]
}

// Mail attachments are base64 encoded: 4 bytes out for every 3 bytes in, plus a CRLF after every 76 characters.
// Mail servers limit this encoded size, not the size of the files.
def encodedAttachmentsSize(attachments) {
    def bytes = attachmentsSize(attachments).toBytes()
    return MemoryUnit.of(Math.ceil(bytes * 4.0d / 3.0d * 78.0d / 76.0d) as long)
}

// The total size of the files, before encoding.
def attachmentsSize(attachments) {
    return MemoryUnit.of(attachmentItems(attachments).sum(0L) { item -> attachmentSize(item) } as long)
}

// Flattens any form sendMail accepts for `attach` into a list of items: a single item, or a collection or array of them.
// Each item is a nextflow.mail.Attachment, File, Path or String path.
def attachmentItems(attachments) {
    if (attachments == null) {
        return []
    }
    if (attachments instanceof Collection || attachments.getClass().isArray()) {
        return attachments.collectMany { item -> attachmentItems(item) }
    }
    return [attachments]
}

// A nextflow.mail.Attachment, which carries headers such as the file name. Checked by name: the language server does not know the class.
def isMailAttachment(item) {
    return item != null && item.getClass().name == 'nextflow.mail.Attachment'
}

// The size in bytes of one attachment item. 0 when it does not exist (sendMail itself will then fail with the missing path).
def attachmentSize(item) {
    if (isMailAttachment(item)) {
        if (item.file != null) {
            return item.file.length()
        }
        def url = item.resource ? item.getClass().getResource(item.resource) : null
        return url == null ? 0L : url.openConnection().contentLengthLong
    }
    if (item instanceof Path) {
        return item.exists() ? item.size() : 0L
    }
    if (item instanceof File) {
        return item.length()
    }
    // sendMail reads a String or GString as a local file path.
    return new File(item.toString()).length()
}

// Where to find an attachment: a cloud URI like gs://bucket/file.pdf, or a local path like /path/to/file.pdf.
// For an Attachment, also the file name and description it would have been sent with.
def describeAttachment(item) {
    if (isMailAttachment(item)) {
        // A Path given to an Attachment was already copied to a local temporary file by Nextflow, so only that copy is known.
        def location = item.file != null ? item.file.absolutePath : "classpath resource ${item.resource}"
        def details = []
        if (item.fileName && item.fileName != item.file?.name) {
            details << "file name: ${item.fileName}"
        }
        if (item.description) {
            details << "description: ${item.description}"
        }
        def size = MemoryUnit.of(attachmentSize(item) as long)
        return "${location} (${size})" + (details ? " [${details.join('; ')}]" : '')
    }
    def location
    if (item instanceof Path) {
        // toUriString() gives gs://, s3:// etc. for cloud paths and a plain path, without file://, for local ones.
        location = item.toAbsolutePath().toUriString()
    } else if (item instanceof File) {
        location = item.absolutePath
    } else {
        // sendMail reads a string as a local path. Keep anything with a scheme as given.
        def str = item.toString()
        location = str.contains('://') ? str : new File(str).absolutePath
    }
    return "${location} (${MemoryUnit.of(attachmentSize(item) as long)})"
}
