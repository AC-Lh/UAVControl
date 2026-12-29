(function () {
    try {
        var theme = localStorage.getItem('hwm_theme');
        if (theme === 'dark' || theme === 'light') {
            document.documentElement.dataset.theme = theme;
        }
    } catch (e) {
        /* localStorage 不可用时保持默认浅色 */
    }
})();
