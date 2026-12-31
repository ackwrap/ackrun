#include <jni.h>
#include <string.h>
#include "_cgo_export.h"

static JavaVM *vm;
static jobject service;
static jmethodID open_method, protect_method, close_method, networks_method, shell_method, install_method;

static JNIEnv *get_env(int *attached) {
    JNIEnv *env = NULL;
    jint state = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
    *attached = state == JNI_EDETACHED;
    if (*attached && (*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) {
        return NULL;
    }
    return env;
}

static int finish_call(JNIEnv *env, int attached, int result) {
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        result = -1;
    }
    if (attached) {
        (*vm)->DetachCurrentThread(vm);
    }
    return result;
}

static int open_tunnel(uintptr_t context, const char *settings) {
    int attached;
    JNIEnv *env = get_env(&attached);
    if (env == NULL) return -1;
    jstring json = (*env)->NewStringUTF(env, settings);
    jint result = -1;
    if (json != NULL) {
        result = (*env)->CallIntMethod(env, (jobject)context, open_method, json);
        (*env)->DeleteLocalRef(env, json);
    }
    return finish_call(env, attached, result);
}

static int protect_socket(uintptr_t context, int fd) {
    int attached;
    JNIEnv *env = get_env(&attached);
    if (env == NULL) return -1;
    jboolean result = (*env)->CallBooleanMethod(env, (jobject)context, protect_method, fd);
    return finish_call(env, attached, result ? 0 : -1);
}

static int close_tunnel(uintptr_t context) {
    int attached;
    JNIEnv *env = get_env(&attached);
    if (env == NULL) return -1;
    jboolean result = (*env)->CallBooleanMethod(env, (jobject)context, close_method);
    return finish_call(env, attached, result ? 0 : -1);
}

static char *network_snapshot(uintptr_t context) {
    int attached;
    JNIEnv *env = get_env(&attached);
    if (env == NULL) return NULL;
    jstring value = (*env)->CallObjectMethod(env, (jobject)context, networks_method);
    char *result = NULL;
    if (!(*env)->ExceptionCheck(env) && value != NULL) {
        const char *text = (*env)->GetStringUTFChars(env, value, NULL);
        if (text != NULL) {
            result = strdup(text);
            (*env)->ReleaseStringUTFChars(env, value, text);
        }
        (*env)->DeleteLocalRef(env, value);
    }
    finish_call(env, attached, 0);
    return result;
}

static int install_package(uintptr_t context, const char *path) {
    int attached;
    JNIEnv *env = get_env(&attached);
    if (env == NULL || path == NULL) return -1;
    jstring value = (*env)->NewStringUTF(env, path);
    jboolean ok = JNI_FALSE;
    if (value != NULL) {
        ok = (*env)->CallBooleanMethod(env, (jobject)context, install_method, value);
        (*env)->DeleteLocalRef(env, value);
    }
    return finish_call(env, attached, ok ? 0 : -1);
}

static jstring take_string(JNIEnv *env, char *value) {
    if (value == NULL) return NULL;
    jstring result = (*env)->NewStringUTF(env, value);
    AckwrapFreeString(value);
    return result;
}

JNIEXPORT jstring JNICALL Java_org_ackwrap_mobile_AckwrapVpnService_startBackend(
        JNIEnv *env, jobject self, jstring path) {
    if (service != NULL) {
        return (*env)->NewStringUTF(env, "{\"error\":\"The backend is already running\"}");
    }
    if ((*env)->GetJavaVM(env, &vm) != JNI_OK) return NULL;
    jclass type = (*env)->GetObjectClass(env, self);
    open_method = (*env)->GetMethodID(env, type, "openTunnel", "(Ljava/lang/String;)I");
    protect_method = (*env)->GetMethodID(env, type, "protectSocket", "(I)Z");
    close_method = (*env)->GetMethodID(env, type, "closeTunnel", "()Z");
    networks_method = (*env)->GetMethodID(env, type, "networkSnapshot", "()Ljava/lang/String;");
    shell_method = (*env)->GetMethodID(env, type, "appShell", "()Ljava/lang/String;");
    install_method = (*env)->GetMethodID(env, type, "installApk", "(Ljava/lang/String;)Z");
    if ((*env)->ExceptionCheck(env)) return NULL;
    service = (*env)->NewGlobalRef(env, self);
    if (service == NULL) return NULL;
    jstring shell_obj = (*env)->CallObjectMethod(env, self, shell_method);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        (*env)->DeleteGlobalRef(env, service);
        service = NULL;
        return NULL;
    }
    const char *shell = shell_obj != NULL ? (*env)->GetStringUTFChars(env, shell_obj, NULL) : NULL;
    const char *directory = (*env)->GetStringUTFChars(env, path, NULL);
    if (directory == NULL) {
        if (shell != NULL) (*env)->ReleaseStringUTFChars(env, shell_obj, shell);
        if (shell_obj != NULL) (*env)->DeleteLocalRef(env, shell_obj);
        (*env)->DeleteGlobalRef(env, service);
        service = NULL;
        return NULL;
    }
    char *result = AckwrapStartVPNBackendWithUpdater((char *)directory, (uintptr_t)service,
        open_tunnel, protect_socket, close_tunnel, network_snapshot,
        (char *)shell, install_package);
    (*env)->ReleaseStringUTFChars(env, path, directory);
    if (shell != NULL) (*env)->ReleaseStringUTFChars(env, shell_obj, shell);
    if (shell_obj != NULL) (*env)->DeleteLocalRef(env, shell_obj);
    return take_string(env, result);
}

JNIEXPORT void JNICALL Java_org_ackwrap_mobile_AckwrapVpnService_networkChanged(JNIEnv *env, jobject self) {
    AckwrapNetworkChanged();
}

JNIEXPORT jstring JNICALL Java_org_ackwrap_mobile_AckwrapVpnService_connectVPN(JNIEnv *env, jobject self) {
    return take_string(env, AckwrapConnectVPN());
}

JNIEXPORT jboolean JNICALL Java_org_ackwrap_mobile_AckwrapVpnService_meshResumePending(JNIEnv *env, jobject self) {
    return AckwrapMeshResumePending() ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jstring JNICALL Java_org_ackwrap_mobile_AckwrapVpnService_disconnectVPN(JNIEnv *env, jobject self) {
    return take_string(env, AckwrapDisconnectVPN());
}

JNIEXPORT jstring JNICALL Java_org_ackwrap_mobile_AckwrapVpnService_stopBackend(JNIEnv *env, jobject self) {
    char *error = AckwrapStop();
    if (service != NULL) {
        (*env)->DeleteGlobalRef(env, service);
        service = NULL;
    }
    return take_string(env, error);
}
