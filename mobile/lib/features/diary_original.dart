part of 'diary.dart';

extension _OriginalAccess on _DiaryState {
  Future<Uint8List?> preferred(
    String account,
    Map<String, dynamic> row,
    String kind,
    bool Function() here,
  ) async {
    Future<bool> allowed() async {
      if (!mounted || !here()) return false;
      final repo = ref.read(identityProvider);
      final scope = '${IdentityRepository.sessionKey}.scope.$account';
      if (await repo.diaryOwner() != account ||
          await vault.read(key: '$scope.个人') != '1') {
        return false;
      }
      final result = await repo.authenticated((a, t) => a.personalArchive(t));
      return result.owner == account && result.trusted && mounted && here();
    }

    Future<NasStore> connect(String folder) async {
      if (!mounted || !here()) throw StateError('scope');
      String name = '', password = '';
      final store = await showDialog<NasStore>(
        context: context,
        builder: (c) => ValueListenableBuilder(
          valueListenable: IdentityRepository.sessionRevision,
          builder: (_, _, _) => !here()
              ? const SizedBox.shrink()
              : AlertDialog(
                  title: Text('读取 NAS $kind'),
                  content: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(folder),
                        TextField(
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(
                            labelText: 'NAS 用户名',
                          ),
                          onChanged: (v) => name = v,
                        ),
                        TextField(
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(labelText: '应用密码'),
                          onChanged: (v) => password = v,
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('取消'),
                    ),
                    TextButton(
                      onPressed: () {
                        if (name.isEmpty ||
                            name.contains(':') ||
                            password.isEmpty) {
                          return;
                        }
                        Navigator.pop(
                          c,
                          NasStore(Uri.parse(folder), name, password),
                        );
                      },
                      child: const Text('读取原件'),
                    ),
                  ],
                ),
        ),
      );
      if (store == null) throw StateError('cancel');
      return store;
    }

    return readPreferred(account, row, kind, connect, allowed);
  }
}
