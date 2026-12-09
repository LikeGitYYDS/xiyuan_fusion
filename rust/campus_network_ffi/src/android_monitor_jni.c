#include <jni.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>

extern char *cn_call(const char *json);
extern void cn_free_string(char *string);

static void clear_command(char *command, jsize size) {
    volatile char *clear = command;
    for (jsize i = 0; i <= size; i++) {
        clear[i] = 0;
    }
    free(command);
}

jbyteArray campus_monitor_command(JNIEnv *env, jbyteArray args) {
    if (args == NULL) {
        return NULL;
    }
    jsize size = (*env)->GetArrayLength(env, args);
    if (size <= 0 || size > 65536) {
        return NULL;
    }
    char *command = malloc((size_t)size + 1);
    if (command == NULL) {
        return NULL;
    }
    (*env)->GetByteArrayRegion(env, args, 0, size, (jbyte *)command);
    if ((*env)->ExceptionCheck(env)) {
        clear_command(command, size);
        return NULL;
    }
    command[size] = '\0';
    char *status = memchr(command, '\0', (size_t)size) == NULL ? cn_call(command) : NULL;
    clear_command(command, size);
    if (status == NULL) {
        return NULL;
    }
    const size_t length = strlen(status);
    jbyteArray result = length <= INT_MAX ? (*env)->NewByteArray(env, (jsize)length) : NULL;
    if (result != NULL) {
        (*env)->SetByteArrayRegion(env, result, 0, (jsize)length, (const jbyte *)status);
    }
    cn_free_string(status);
    return result;
}
